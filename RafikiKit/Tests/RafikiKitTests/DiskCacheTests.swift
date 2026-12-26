import Foundation
import RafikiSDK
import SwiftProtobuf
import Testing

@testable import RafikiKit

@Suite struct DiskCacheTests {
    private func temporaryRoot() throws -> (parent: URL, root: URL) {
        let parent = FileManager.default.temporaryDirectory
            .appending(path: "DiskCacheTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        return (parent, parent.appending(path: "rafiki", directoryHint: .isDirectory))
    }

    private func cacheFile(
        _ root: URL, epoch: Int = RafikiProtocol.epoch, server: UUID, _ parts: String...
    ) -> URL {
        var url =
            root
            .appending(path: "e\(epoch)", directoryHint: .isDirectory)
            .appending(path: server.uuidString, directoryHint: .isDirectory)
        for part in parts { url = url.appending(path: part) }
        return url
    }

    private func agentsResponse(_ ids: [String]) -> Rafiki_V1_ListChildrenResponse {
        var response = Rafiki_V1_ListChildrenResponse()
        response.children = ids.map { id in
            var child = Rafiki_V1_ChildSummary()
            child.childID = id
            child.name = "Name \(id)"
            return child
        }
        return response
    }

    private func question(_ id: String) -> Rafiki_V1_Question {
        var question = Rafiki_V1_Question()
        question.id = id
        question.title = "Title \(id)"
        question.body = "Body \(id)"
        question.rev = 2
        return question
    }

    private func event(ordinal: Int32, text: String = "") -> Rafiki_V1_Event {
        var event = Rafiki_V1_Event()
        event.ordinal = ordinal
        if !text.isEmpty {
            var textBlock = Rafiki_V1_TextBlock()
            textBlock.text = text
            var block = Rafiki_V1_ContentBlock()
            block.text = textBlock
            var message = Rafiki_V1_UserMessage()
            message.content = [block]
            event.userMessage = message
        }
        return event
    }

    private func tree(_ root: URL) throws -> [String] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        else { return [] }
        var paths: [String] = []
        for case let url as URL in enumerator {
            paths.append(url.path(percentEncoded: false))
        }
        return paths.sorted()
    }

    @Test func roundTripsForAllThree() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = UUID()
        let agents = agentsResponse(["child_1", "child_2"])
        let questions = [question("q1"), question("q2")]
        let events = [event(ordinal: 1), event(ordinal: 2)]

        await cache.saveAgents(agents, server: server)
        await cache.saveQuestions(questions, server: server)
        await cache.saveTranscript(events, server: server, childID: "child_1")

        let cachedAgents = await cache.agents(server: server)
        let cachedQuestions = await cache.questions(server: server)
        let cachedEvents = await cache.transcript(server: server, childID: "child_1")
        #expect(cachedAgents?.value == agents)
        #expect(cachedQuestions?.value == questions)
        #expect(cachedEvents?.value == events)
    }

    @Test func defaultRootIsTheAppCacheDirectory() throws {
        let root = try DiskCache.defaultRoot()
        let caches = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        #expect(root.lastPathComponent == "dev.graveland.rafiki")
        #expect(
            root.deletingLastPathComponent().path(percentEncoded: false)
                == caches.path(percentEncoded: false))
    }

    @Test func savedAtIsWhenItWasSaved() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = UUID()

        await cache.saveAgents(agentsResponse(["child_1"]), server: server)
        let url = cacheFile(root, server: server, "agents.pb")
        let known = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: known], ofItemAtPath: url.path(percentEncoded: false))

        let cached = await cache.agents(server: server)
        #expect(cached != nil)
        #expect(abs((cached?.savedAt ?? .distantPast).timeIntervalSince(known)) < 0.01)
    }

    @Test func anotherEpochIsWiped() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let server = UUID()
        let oldCache = DiskCache(root: root, epoch: 8)
        await oldCache.saveAgents(agentsResponse(["child_1"]), server: server)
        await oldCache.saveQuestions([question("q1")], server: server)
        await oldCache.saveTranscript([event(ordinal: 1)], server: server, childID: "child_1")
        let stray = root.appending(path: "stray")
        try Data().write(to: stray)

        let nextCache = DiskCache(root: root, epoch: 9)
        let oldEpoch = root.appending(path: "e8", directoryHint: .isDirectory)
        #expect(!FileManager.default.fileExists(atPath: oldEpoch.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: stray.path(percentEncoded: false)))
        let agents = await nextCache.agents(server: server)
        let questions = await nextCache.questions(server: server)
        let transcript = await nextCache.transcript(server: server, childID: "child_1")
        #expect(agents == nil)
        #expect(questions == nil)
        #expect(transcript == nil)
    }

    @Test func wipingAServerLeavesTheOthers() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let first = UUID()
        let second = UUID()
        let agents = agentsResponse(["shared"])
        let questions = [question("shared")]
        let events = [event(ordinal: 1)]
        for server in [first, second] {
            await cache.saveAgents(agents, server: server)
            await cache.saveQuestions(questions, server: server)
            await cache.saveTranscript(events, server: server, childID: "child_1")
        }

        await cache.wipe(server: first)

        let firstAgents = await cache.agents(server: first)
        let firstQuestions = await cache.questions(server: first)
        let firstTranscript = await cache.transcript(server: first, childID: "child_1")
        let secondAgents = await cache.agents(server: second)
        let secondQuestions = await cache.questions(server: second)
        let secondTranscript = await cache.transcript(server: second, childID: "child_1")
        #expect(firstAgents == nil)
        #expect(firstQuestions == nil)
        #expect(firstTranscript == nil)
        #expect(secondAgents?.value == agents)
        #expect(secondQuestions?.value == questions)
        #expect(secondTranscript?.value == events)
    }

    @Test func hostileChildIDsTouchNothing() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = UUID()
        let before = try tree(parent)
        let hostile = ["../x", "a/b", "", ".", String(repeating: "a", count: 200)]

        for childID in hostile {
            await cache.saveTranscript([event(ordinal: 1)], server: server, childID: childID)
            let cached = await cache.transcript(server: server, childID: childID)
            #expect(cached == nil)
            let outside = try FileManager.default.contentsOfDirectory(
                atPath: parent.path(percentEncoded: false)
            ).sorted()
            #expect(outside == ["rafiki"])
            let after = try tree(parent)
            #expect(after == before)
        }
    }

    @Test func onlyTheNewestEventsAreKept() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = UUID()
        let events = (0..<350).map { index -> Rafiki_V1_Event in
            var event = Rafiki_V1_Event()
            event.ordinal = Int32(index)
            return event
        }

        await cache.saveTranscript(events, server: server, childID: "child_1")

        let cached = await cache.transcript(server: server, childID: "child_1")
        let ordinals = cached?.value.map(\.ordinal) ?? []
        #expect(ordinals.count == 300)
        #expect(ordinals == (50..<350).map { Int32($0) })
    }

    @Test func anOversizeTailIsTrimmed() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = UUID()
        let huge = String(repeating: "x", count: DiskCache.transcriptByteLimit)
        let events = [event(ordinal: 0, text: huge), event(ordinal: 1), event(ordinal: 2)]

        await cache.saveTranscript(events, server: server, childID: "child_1")

        let cached = await cache.transcript(server: server, childID: "child_1")
        let ordinals = cached?.value.map(\.ordinal) ?? []
        #expect(ordinals == [1, 2])
    }

    @Test func anOversizeNewestEventDeletesTheOldFile() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = UUID()
        await cache.saveTranscript([event(ordinal: 1)], server: server, childID: "child_1")
        let huge = String(repeating: "x", count: DiskCache.transcriptByteLimit)
        let events = [event(ordinal: 1), event(ordinal: 2, text: huge)]

        await cache.saveTranscript(events, server: server, childID: "child_1")

        let cached = await cache.transcript(server: server, childID: "child_1")
        #expect(cached == nil)
        let url = cacheFile(root, server: server, "transcripts", "child_1.pb")
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    @Test func anOversizeTranscriptDropsSeveralOldEvents() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = UUID()
        let events = [
            event(ordinal: 0, text: String(repeating: "a", count: 500_000)),
            event(ordinal: 1, text: String(repeating: "b", count: 2_500_000)),
            event(ordinal: 2, text: String(repeating: "c", count: 2_500_000)),
        ]

        await cache.saveTranscript(events, server: server, childID: "child_1")

        let cached = await cache.transcript(server: server, childID: "child_1")
        let ordinals = cached?.value.map(\.ordinal) ?? []
        #expect(ordinals == [2])
    }

    @Test func theLeastRecentlyUsedGoesFirst() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let server = UUID()
        let sample = event(ordinal: 1, text: String(repeating: "a", count: 1000))
        var response = Rafiki_V1_GetHistoryResponse()
        response.events = [sample]
        let size = try response.serializedData().count
        let cache = DiskCache(root: root, byteLimit: size * 2 + size / 2)

        await cache.saveTranscript([sample], server: server, childID: "a")
        try await Task.sleep(for: .milliseconds(50))
        await cache.saveTranscript([sample], server: server, childID: "b")
        try await Task.sleep(for: .milliseconds(50))
        _ = await cache.transcript(server: server, childID: "a")
        try await Task.sleep(for: .milliseconds(50))
        await cache.saveTranscript([sample], server: server, childID: "c")

        let a = await cache.transcript(server: server, childID: "a")
        let b = await cache.transcript(server: server, childID: "b")
        let c = await cache.transcript(server: server, childID: "c")
        #expect(a?.value == [sample])
        #expect(b == nil)
        #expect(c?.value == [sample])
    }

    @Test func aCorruptFileReadsAsNothingAndIsRemoved() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = UUID()
        let corrupt = Data([0x00, 0x00, 0x00])

        await cache.saveAgents(agentsResponse(["child_1"]), server: server)
        let agentsURL = cacheFile(root, server: server, "agents.pb")
        try corrupt.write(to: agentsURL, options: .atomic)
        let cachedAgents = await cache.agents(server: server)
        #expect(cachedAgents == nil)
        #expect(!FileManager.default.fileExists(atPath: agentsURL.path(percentEncoded: false)))

        await cache.saveQuestions([question("q1")], server: server)
        let questionsURL = cacheFile(root, server: server, "questions.pb")
        try corrupt.write(to: questionsURL, options: .atomic)
        let cachedQuestions = await cache.questions(server: server)
        #expect(cachedQuestions == nil)
        #expect(!FileManager.default.fileExists(atPath: questionsURL.path(percentEncoded: false)))

        await cache.saveTranscript([event(ordinal: 1)], server: server, childID: "child_1")
        let transcriptURL = cacheFile(root, server: server, "transcripts", "child_1.pb")
        try corrupt.write(to: transcriptURL, options: .atomic)
        let cachedTranscript = await cache.transcript(server: server, childID: "child_1")
        #expect(cachedTranscript == nil)
        #expect(!FileManager.default.fileExists(atPath: transcriptURL.path(percentEncoded: false)))
    }
}
