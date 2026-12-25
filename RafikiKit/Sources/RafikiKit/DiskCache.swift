import Foundation
import OSLog
import RafikiSDK
import SwiftProtobuf

private let cacheLog = Logger(subsystem: "dev.graveland.Rafiki", category: "DiskCache")

/// A cached value and the modification date of the file it was read from.
public struct Cached<Value: Sendable>: Sendable {
    public let value: Value
    public let savedAt: Date

    public init(value: Value, savedAt: Date) {
        self.value = value
        self.savedAt = savedAt
    }
}

/// The on-disk cache, for drawing only. The daemon is always right.
public actor DiskCache {
    static let transcriptEventLimit = 300
    static let transcriptByteLimit = 4_000_000

    private let root: URL
    private let epoch: Int
    private let byteLimit: Int

    /// `root` is a directory this cache owns alone.
    public init(root: URL, epoch: Int = RafikiProtocol.epoch, byteLimit: Int = 100_000_000) {
        self.root = root
        self.epoch = epoch
        self.byteLimit = byteLimit
        Self.prepare(root: root, epoch: epoch)
    }

    /// `<Caches>/dev.graveland.Rafiki`
    public static func defaultRoot() throws -> URL {
        try FileManager.default
            .url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            .appending(path: "dev.graveland.Rafiki", directoryHint: .isDirectory)
    }

    public func agents(server: UUID) -> Cached<Rafiki_V1_ListChildrenResponse>? {
        read(Rafiki_V1_ListChildrenResponse.self, at: agentsURL(server))
    }

    public func saveAgents(_ value: Rafiki_V1_ListChildrenResponse, server: UUID) {
        guard let data = serialize(value) else { return }
        _ = write(data, to: agentsURL(server))
    }

    public func questions(server: UUID) -> Cached<[Rafiki_V1_Question]>? {
        guard let response = read(Rafiki_V1_ListQuestionsResponse.self, at: questionsURL(server)) else {
            return nil
        }
        return Cached(value: response.value.questions, savedAt: response.savedAt)
    }

    public func saveQuestions(_ value: [Rafiki_V1_Question], server: UUID) {
        var response = Rafiki_V1_ListQuestionsResponse()
        response.questions = value
        guard let data = serialize(response) else { return }
        _ = write(data, to: questionsURL(server))
    }

    public func transcript(server: UUID, childID: String) -> Cached<[Rafiki_V1_Event]>? {
        guard Self.isValidChildID(childID) else { return nil }
        let url = transcriptURL(server, childID)
        guard let response = read(Rafiki_V1_GetHistoryResponse.self, at: url) else { return nil }
        touch(url)
        return Cached(value: response.value.events, savedAt: response.savedAt)
    }

    public func saveTranscript(_ events: [Rafiki_V1_Event], server: UUID, childID: String) {
        guard Self.isValidChildID(childID) else { return }
        let url = transcriptURL(server, childID)
        guard let data = transcriptData(for: events) else {
            Self.removeItem(at: url)
            return
        }
        if write(data, to: url) {
            touch(url)
            trimTranscripts(server: server, keeping: url)
        }
    }

    public func wipe(server: UUID) {
        Self.removeItem(at: serverDirectory(server))
    }

    private var epochDirectory: URL {
        root.appending(path: "e\(epoch)", directoryHint: .isDirectory)
    }

    private func serverDirectory(_ server: UUID) -> URL {
        epochDirectory.appending(path: server.uuidString, directoryHint: .isDirectory)
    }

    private func transcriptsDirectory(_ server: UUID) -> URL {
        serverDirectory(server).appending(path: "transcripts", directoryHint: .isDirectory)
    }

    private func agentsURL(_ server: UUID) -> URL {
        serverDirectory(server).appending(path: "agents.pb")
    }

    private func questionsURL(_ server: UUID) -> URL {
        serverDirectory(server).appending(path: "questions.pb")
    }

    private func transcriptURL(_ server: UUID, _ childID: String) -> URL {
        transcriptsDirectory(server).appending(path: "\(childID).pb")
    }

    private func read<M: Message & Sendable>(_ type: M.Type, at url: URL) -> Cached<M>? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let value: M
        do {
            value = try M(serializedBytes: data)
        } catch {
            Self.removeItem(at: url)
            return nil
        }
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        return Cached(value: value, savedAt: values?.contentModificationDate ?? Date())
    }

    private func write(_ data: Data, to url: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var options: Data.WritingOptions = [.atomic]
            #if os(iOS)
                options.insert(.completeFileProtection)
            #endif
            try data.write(to: url, options: options)
            return true
        } catch {
            Self.logFailure("cache write failed", error)
            return false
        }
    }

    private func serialize<M: Message>(_ message: M) -> Data? {
        do {
            return try message.serializedData()
        } catch {
            Self.logFailure("cache encode failed", error)
            return nil
        }
    }

    private func transcriptData(for events: [Rafiki_V1_Event]) -> Data? {
        let newest = Array(events.suffix(Self.transcriptEventLimit))
        if newest.isEmpty {
            return serialize(Rafiki_V1_GetHistoryResponse())
        }
        var total = 0
        var kept = 0
        for event in newest.reversed() {
            guard let encoded = serialize(event) else { return nil }
            let size = Self.encodedEventSize(encoded.count)
            if total + size >= Self.transcriptByteLimit { break }
            total += size
            kept += 1
        }
        if kept == 0 { return nil }
        var response = Rafiki_V1_GetHistoryResponse()
        response.events = Array(newest.suffix(kept))
        return serialize(response)
    }

    /// The response's events field is field 1 and length delimited, so each
    /// event is a one byte tag, a varint length, and its serialized bytes.
    private static func encodedEventSize(_ payloadSize: Int) -> Int {
        var remaining = payloadSize
        var lengthBytes = 1
        while remaining >= 0x80 {
            remaining >>= 7
            lengthBytes += 1
        }
        return 1 + lengthBytes + payloadSize
    }

    private func touch(_ url: URL) {
        var values = URLResourceValues()
        values.contentAccessDate = Date()
        var target = url
        try? target.setResourceValues(values)
    }

    private func trimTranscripts(server: UUID, keeping saved: URL) {
        let directory = transcriptsDirectory(server)
        let keys: Set<URLResourceKey> = [
            .contentAccessDateKey, .contentModificationDateKey, .fileSizeKey, .isRegularFileKey,
        ]
        guard
            let urls = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: Array(keys))
        else { return }
        var entries: [(url: URL, size: Int, lastUsed: Date)] = []
        for url in urls where url.lastPathComponent.hasSuffix(".pb") {
            guard let values = try? url.resourceValues(forKeys: keys),
                values.isRegularFile == true,
                let size = values.fileSize
            else { continue }
            let lastUsed = values.contentAccessDate ?? values.contentModificationDate ?? .distantPast
            entries.append((url, size, lastUsed))
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > byteLimit else { return }
        let savedPath = saved.standardizedFileURL.path(percentEncoded: false)
        let candidates =
            entries
            .filter { $0.url.standardizedFileURL.path(percentEncoded: false) != savedPath }
            .sorted { $0.lastUsed < $1.lastUsed }
        for candidate in candidates {
            guard total > byteLimit else { break }
            if Self.removeItem(at: candidate.url) {
                total -= candidate.size
            }
        }
    }

    private static func logFailure(_ message: String, _ error: Error) {
        cacheLog.error("\(message, privacy: .public): \(String(describing: error), privacy: .public)")
    }

    @discardableResult
    private static func removeItem(at url: URL) -> Bool {
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            let error = error as NSError
            if error.domain == NSCocoaErrorDomain, error.code == NSFileNoSuchFileError {
                return true
            }
            if error.domain == NSPOSIXErrorDomain, error.code == Int(POSIXErrorCode.ENOENT.rawValue) {
                return true
            }
            Self.logFailure("cache remove failed", error)
            return false
        }
    }

    private static func isValidChildID(_ childID: String) -> Bool {
        let bytes = Array(childID.utf8)
        guard (1...128).contains(bytes.count) else { return false }
        return bytes.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122)
                || byte == 45 || byte == 95
        }
    }

    private static func prepare(root: URL, epoch: Int) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        } catch {
            Self.logFailure("cache root create failed", error)
            return
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var target = root
        try? target.setResourceValues(values)
        let keep = "e\(epoch)"
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return
        }
        for entry in entries where entry.lastPathComponent != keep {
            Self.removeItem(at: entry)
        }
    }
}
