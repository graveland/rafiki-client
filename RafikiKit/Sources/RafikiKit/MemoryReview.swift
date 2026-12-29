import CryptoKit
import Foundation
import Observation
import RafikiSDK

/// The changes that agents propose to the protected memories of a server: instructions that every
/// later session starts with. They wait here until the operator approves or rejects each one.
@MainActor @Observable
public final class MemoryReview {
    public enum Outcome: Equatable, Sendable {
        case decided
        /// It was not decided. The text says why.
        case refused(String)
    }

    public private(set) var items: [Rafiki_V1_PendingMemory] = [] {
        didSet {
            let before = Dictionary(oldValue.map { ($0.id, $0.reviewGeneration) }) { first, _ in first }
            onChange?(Self.justProposed(items, before: before, now: Date()))
        }
    }
    public private(set) var hasMore = false
    public private(set) var isLoading = false
    /// Whether a list was read at all, so that an empty one means there is nothing to review.
    public private(set) var isLoaded = false
    /// When the reading of the list began. It says nothing of a later proposal.
    public private(set) var readAt: Date?
    public private(set) var error: String?
    public private(set) var isDeciding = false

    /// Called when the list was read or changed, with the proposals that an agent has just made.
    public var onChange: (([Rafiki_V1_PendingMemory]) -> Void)?

    /// Called with the path of a task that changed, which the same stream tells of, and with nil
    /// when the stream is opened: what changed before that is not told.
    var onTaskChange: ((String?) -> Void)?

    /// A proposal older than this was not just made. It waited while the app was not running.
    static let maxAge: TimeInterval = 10 * 60

    private var cursor = ""
    private var watch: Task<Void, Never>?
    /// Tells an answer to the last question from one that comes late.
    private var generation = 0
    private let client: RafikiClient

    public init(client: RafikiClient) { self.client = client }

    isolated deinit { watch?.cancel() }

    /// Reads the list, and again whenever a proposal is made or decided. An old server does not
    /// tell of either: there the list is only read when the connection opens.
    public func start() {
        watch?.cancel()
        let client = client
        watch = Task { [weak self] in
            var backoff = Backoff(initial: .seconds(1), max: .seconds(60))
            while !Task.isCancelled {
                self?.onTaskChange?(nil)
                await self?.load()
                do {
                    for try await item in MemoryCalls.changes(client) {
                        guard case .message(let change) = item else { continue }
                        backoff.reset()
                        if change.op == "proposal" { await self?.load() }
                        if change.kind == "task" { self?.onTaskChange?(change.path) }
                    }
                } catch let error as RafikiError where error.kind == .idle {
                    // Nothing changes for hours. Opening again finds out whether the server is
                    // still there, and reads what the last stream may have missed.
                    continue
                } catch let error as RafikiError
                    where !error.isRetryable
                    && error.kind != .other(.resourceExhausted)
                {
                    return
                } catch {}
                try? await Task.sleep(for: backoff.next())
                if self == nil { return }
            }
        }
    }

    public func stop() {
        watch?.cancel()
        watch = nil
    }

    static func justProposed(
        _ items: [Rafiki_V1_PendingMemory], before: [String: Int64], now: Date
    ) -> [Rafiki_V1_PendingMemory] {
        items.filter {
            before[$0.id] != $0.reviewGeneration && $0.hasPendingAt
                && now.timeIntervalSince($0.pendingAt.date) <= maxAge
        }
    }

    /// How many wait, as a badge shows it: nil for none.
    public var badge: String? {
        items.isEmpty ? nil : "\(items.count)\(hasMore ? "+" : "")"
    }

    /// Reads the list.
    public func load() async { await read(more: false) }

    public func loadMore() async {
        guard hasMore, !isLoading else { return }
        await read(more: true)
    }

    /// The proposal that took the place of this one while it was read, if there is one.
    public func newer(than item: Rafiki_V1_PendingMemory) -> Rafiki_V1_PendingMemory? {
        items.first { $0.id == item.id && $0.reviewGeneration != item.reviewGeneration }
    }

    /// Decides on exactly the texts of `item`. The daemon refuses when either has changed since.
    public func decide(_ item: Rafiki_V1_PendingMemory, approve: Bool) async -> Outcome {
        guard !isDeciding else { return .refused("Another decision is still being sent.") }
        guard Self.isProven(item) else {
            return .refused("This text does not match its checksum. Reload the list.")
        }
        isDeciding = true
        defer { isDeciding = false }
        let outcome: Outcome
        do {
            try await MemoryCalls.decide(client, item, approve: approve)
            items.removeAll { $0.id == item.id }
            outcome = .decided
        } catch {
            outcome = .refused(Self.text(error))
        }
        await load()
        return outcome
    }

    /// Whether the checksums that a decision is bound to are those of the texts that were shown.
    nonisolated static func isProven(_ item: Rafiki_V1_PendingMemory) -> Bool {
        !item.id.isEmpty && item.reviewGeneration > 0 && item.liveSha256 == sha256(item.liveBody)
            && item.pendingSha256 == sha256(item.pendingBody)
    }

    nonisolated static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func text(_ error: any Error) -> String {
        guard let error = error as? RafikiError else { return error.localizedDescription }
        switch error.reason {
        case "memory_stale_review": return "The proposal changed. Read it again before you decide."
        case "memory_pending_locked", "memory_lifecycle_conflict":
            return "The memory has changed, so nothing was decided."
        default: break
        }
        switch error.kind {
        case .unauthenticated, .other(.permissionDenied):
            return "Only the user who owns these memories can decide on them."
        case .other(.unimplemented): return "This server is too old to review memories."
        case .other(.invalidArgument), .epochMismatch, .apiLevelTooOld, .invalidURL:
            return error.message
        case .unavailable, .idle, .other:
            // The answer can be lost after the daemon did it.
            return "No answer came, so the decision may or may not have been saved. "
                + "If the proposal is still in the list, decide again."
        }
    }

    private func read(more: Bool) async {
        generation += 1
        let mine = generation
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        let began = Date()
        do {
            let page = try await MemoryCalls.pending(client, after: more ? cursor : "")
            guard mine == generation else { return }
            items = more ? items + page.pending : page.pending
            cursor = page.nextPageToken
            hasMore = !cursor.isEmpty
            isLoaded = true
            if !more { readAt = began }
            error = nil
        } catch {
            guard mine == generation, !(error is CancellationError), !Task.isCancelled else { return }
            self.error = (error as? RafikiError)?.message ?? error.localizedDescription
        }
    }
}

/// What a proposal does to the memory, line by line.
public struct MemoryDiff: Equatable, Sendable {
    public enum Change: Sendable {
        case new, edit, deletion, none

        /// Without the lines, for a row of the list.
        public init(_ item: Rafiki_V1_PendingMemory) {
            if item.pendingDelete {
                self = .deletion
            } else if item.liveBody.utf8.elementsEqual(item.pendingBody.utf8) {
                self = .none
            } else {
                self = item.liveBody.isEmpty ? .new : .edit
            }
        }
    }

    public struct Line: Identifiable, Equatable, Sendable {
        public enum Kind: Sendable { case same, removed, added }

        public let id: Int
        public let kind: Kind
        public let text: VisibleText
    }

    public let change: Change
    public let lines: [Line]
    /// How many characters of each text cannot be seen, or change how others look.
    public let hiddenInLive: Int
    public let hiddenInProposal: Int

    public init(_ item: Rafiki_V1_PendingMemory) {
        let old = Self.lines(of: item.liveBody)
        let new = item.pendingDelete ? [] : Self.lines(of: item.pendingBody)
        change = Change(item)
        hiddenInLive = VisibleText(item.liveBody).hidden
        hiddenInProposal = item.pendingDelete ? 0 : VisibleText(item.pendingBody).hidden

        var removed: Set<Int> = []
        var added: Set<Int> = []
        for step in new.difference(from: old) {
            switch step {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var lines: [Line] = []
        func add(_ kind: Line.Kind, _ line: [UInt8]) {
            // Two lines that differ only in the line end would look the same.
            let isWhole = line.last == UInt8(ascii: "\n")
            let text = String(decoding: isWhole ? line.dropLast() : line[...], as: UTF8.self)
            lines.append(
                Line(
                    id: lines.count, kind: kind,
                    text: VisibleText(
                        text, endsWithout: !isWhole && kind != .same && !old.isEmpty && !new.isEmpty)))
        }
        var (from, to) = (0, 0)
        while from < old.count || to < new.count {
            if from < old.count, removed.contains(from) {
                add(.removed, old[from])
                from += 1
            } else if to < new.count, added.contains(to) {
                add(.added, new[to])
                to += 1
            } else {
                add(.same, old[from])
                from += 1
                to += 1
            }
        }
        self.lines = lines
    }

    /// The exact bytes of each line with its end. Strings that look alike are equal in Swift even
    /// when their bytes are not.
    static func lines(of text: String) -> [[UInt8]] {
        var lines: [[UInt8]] = []
        var line: [UInt8] = []
        for byte in text.utf8 {
            line.append(byte)
            if byte == UInt8(ascii: "\n") {
                lines.append(line)
                line = []
            }
        }
        if !line.isEmpty { lines.append(line) }
        return lines
    }
}

/// Text in which every character that would not be seen is spelled out. What is approved here
/// instructs agents, and they read the hidden characters too.
///
/// The rules are those of rafiki's `memoryVisibleText` (`pkg/tui/memory_review.go`).
public struct VisibleText: Equatable, Sendable {
    public struct Piece: Equatable, Sendable {
        public let text: String
        public let isHidden: Bool
    }

    public private(set) var pieces: [Piece] = []
    /// How many hidden characters there are.
    public private(set) var hidden = 0

    public var plain: String { pieces.map(\.text).joined() }

    /// `endsWithout` marks the text as the end of a file without a line end.
    public init(_ text: String, endsWithout: Bool = false) {
        var plain = String.UnicodeScalarView()
        func flush() {
            if !plain.isEmpty { pieces.append(Piece(text: String(plain), isHidden: false)) }
            plain.removeAll()
        }
        for scalar in text.unicodeScalars {
            let name: String
            switch scalar {
            case "\n", "\t":
                plain.append(scalar)
                continue
            case "\r": name = "CR"
            case "\u{1B}": name = "ESC"
            // Else plain text could pass for one of these marks.
            case "\u{27E8}": name = "U+27E8"
            default:
                guard Self.isHidden(scalar) else {
                    plain.append(scalar)
                    continue
                }
                name = String(format: "U+%04X", scalar.value)
            }
            flush()
            pieces.append(Piece(text: "\u{27E8}\(name)\u{27E9}", isHidden: true))
            if scalar != "\u{27E8}" { hidden += 1 }
        }
        flush()
        if endsWithout { pieces.append(Piece(text: "\u{27E8}no line end\u{27E9}", isHidden: true)) }
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == " " { return false }
        if scalar.properties.isDefaultIgnorableCodePoint { return true }
        switch scalar.properties.generalCategory {
        case .control, .format, .surrogate, .privateUse, .unassigned, .spaceSeparator, .lineSeparator,
            .paragraphSeparator, .nonspacingMark, .enclosingMark:
            return true
        default: return false
        }
    }
}

enum MemoryCalls {
    static func changes(
        _ client: RafikiClient
    ) -> AsyncThrowingStream<StreamItem<Rafiki_V1_TreeChange>, Error> {
        client.stream(Rafiki_V1_WatchTreeRequest(), idle: .seconds(600)) { $0.watchTree() }
    }

    static func pending(
        _ client: RafikiClient, after token: String
    ) async throws -> Rafiki_V1_ListPendingMemoriesResponse {
        try await client.call { await $0.listPendingMemories(request: .with { $0.pageToken = token }) }
    }

    static func decide(
        _ client: RafikiClient, _ item: Rafiki_V1_PendingMemory, approve: Bool
    ) async throws {
        if approve {
            let _: Rafiki_V1_ApproveMemoryResponse = try await client.call {
                await $0.approveMemory(
                    request: .with {
                        $0.id = item.id
                        $0.expectReviewGeneration = item.reviewGeneration
                        $0.expectPendingSha256 = item.pendingSha256
                        $0.expectLiveSha256 = item.liveSha256
                    })
            }
        } else {
            let _: Rafiki_V1_RejectMemoryResponse = try await client.call {
                await $0.rejectMemory(
                    request: .with {
                        $0.id = item.id
                        $0.expectReviewGeneration = item.reviewGeneration
                        $0.expectPendingSha256 = item.pendingSha256
                        $0.expectLiveSha256 = item.liveSha256
                    })
            }
        }
    }
}
