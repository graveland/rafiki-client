import Foundation
import RafikiSDK
import SwiftProtobuf
import Synchronization
import Testing

@testable import RafikiKit

private func temporaryRoot() throws -> (parent: URL, root: URL) {
    let parent = FileManager.default.temporaryDirectory
        .appending(path: "ServerSessionTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    return (parent, parent.appending(path: "rafiki", directoryHint: .isDirectory))
}

private func serverDirectory(root: URL, server: UUID) -> URL {
    root
        .appending(path: "e\(RafikiProtocol.epoch)", directoryHint: .isDirectory)
        .appending(path: server.uuidString, directoryHint: .isDirectory)
}

private func files(under root: URL) -> [String] {
    let keys: Set<URLResourceKey> = [.isRegularFileKey]
    guard
        let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: Array(keys))
    else { return [] }
    var paths: [String] = []
    for case let url as URL in enumerator {
        if (try? url.resourceValues(forKeys: keys))?.isRegularFile == true {
            paths.append(url.path(percentEncoded: false))
        }
    }
    return paths.sorted()
}

private func listing(_ summaries: [Rafiki_V1_ChildSummary])
    -> Rafiki_V1_ListChildrenResponse
{
    var response = Rafiki_V1_ListChildrenResponse()
    response.children = summaries
    return response
}

private func summary(
    _ id: String, _ name: String = "", status: String = "idle"
) -> Rafiki_V1_ChildSummary {
    var value = Rafiki_V1_ChildSummary()
    value.childID = id
    value.name = name
    value.status = status
    return value
}

private func question(_ id: String, state: String = "open") -> Rafiki_V1_Question {
    Rafiki_V1_Question.with {
        $0.id = id
        $0.title = "Title \(id)"
        $0.state = state
    }
}

private func event(ordinal: Int32, text: String = "hello") -> Rafiki_V1_Event {
    var event = Rafiki_V1_Event()
    event.ordinal = ordinal
    var message = Rafiki_V1_UserMessage()
    var block = Rafiki_V1_ContentBlock()
    var value = Rafiki_V1_TextBlock()
    value.text = text
    block.text = value
    message.content = [block]
    event.userMessage = message
    return event
}

private func snapshotEnd() -> Rafiki_V1_QuestionChange {
    Rafiki_V1_QuestionChange.with { $0.snapshotEnd = true }
}

private func isMethod(_ request: StubServer.Request, _ name: String) -> Bool {
    request.method.lowercased() == name
}

private func count(_ server: StubServer, _ name: String) -> Int {
    server.requests.filter { isMethod($0, name) }.count
}

private func makeSession(
    _ server: StubServer, _ profile: ServerProfile, _ cache: DiskCache,
    resumeDelay: Duration = .milliseconds(20), saveDelay: Duration = .milliseconds(20),
    paths: AsyncStream<Void> = AsyncStream<Void> { _ in },
    transcriptLoader: (@Sendable (String) async -> Cached<[Rafiki_V1_Event]>?)? = nil
) async throws -> ServerSession {
    try await ServerSession(
        server: profile, token: "t", cache: cache, pathChanges: paths,
        resumeDelay: resumeDelay, saveDelay: saveDelay, transcriptLoader: transcriptLoader)
}

private func liveHandler(_ request: StubServer.Request) throws -> StubServer.Answer {
    if isMethod(request, "listchildren") {
        return try StubServer.Answer.unary(listing([summary("c1", status: "idle")]))
    }
    if isMethod(request, "streamevents") {
        return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
    }
    if isMethod(request, "watchquestions") {
        return try StubServer.Answer.stream([snapshotEnd()], .silent)
    }
    if isMethod(request, "getchild") {
        return try StubServer.Answer.unary(Rafiki_V1_GetChildResponse())
    }
    if isMethod(request, "gethistory") {
        var response = Rafiki_V1_GetHistoryResponse()
        response.events = [event(ordinal: 1)]
        return try StubServer.Answer.unary(response)
    }
    return try StubServer.Answer.error(404, code: "not_found")
}

private final class RequestGate: Sendable {
    struct State: Sendable {
        var blocking = false
        var entered = 0
        var released = false
        var finished = false
    }

    let state = Mutex(State())

    func blockIfRequested() {
        let blocked = state.withLock { state in
            guard state.blocking else { return false }
            state.blocking = false
            state.entered += 1
            return true
        }
        guard blocked else { return }
        while !state.withLock({ $0.released }) {
            Thread.sleep(forTimeInterval: 0.005)
        }
        state.withLock { $0.finished = true }
    }

    func startBlocking() {
        state.withLock { $0.blocking = true }
    }

    func release() {
        state.withLock { $0.released = true }
    }
}

private func epochMismatchAnswer(_ request: StubServer.Request) throws -> StubServer.Answer {
    var answer: StubServer.Answer
    if isMethod(request, "listchildren") {
        answer = try StubServer.Answer.unary(listing([]))
    } else {
        answer = try StubServer.Answer.stream([Rafiki_V1_QuestionChange](), .silent)
    }
    answer.headers["Rafiki-Protocol"] = "42"
    return answer
}

@MainActor
private func waitUntil(
    _ timeout: Duration = .seconds(5), _ condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

@Suite @MainActor struct ServerSessionTests {
    @Test func cachedContentIsThereBeforeAnythingStarts() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in
            try StubServer.Answer.error(500, code: "internal")
        }
        let profile = ServerProfile(name: "s", url: server.url)
        await cache.saveAgents(listing([summary("c1", "one")]), server: profile.id)
        await cache.saveQuestions([question("q1")], server: profile.id)
        await cache.saveTranscript([event(ordinal: 1)], server: profile.id, childID: "c1")

        let session = try await ServerSession.open(
            server: profile, token: "t", cache: cache, pathChanges: AsyncStream { _ in })
        #expect(session.agents.tree.agent("c1")?.name == "one")
        #expect(session.questions.questions.map(\.id) == ["q1"])
        #expect(session.cachedAt != nil)
        #expect(session.agents.state == .stopped)
        #expect(session.questions.state == .stopped)
        #expect(!session.isOnline)
        #expect(session.problem == nil)

        let transcript = await session.openTranscript("c1")
        #expect(transcript.transcript.held.count == 1)
        #expect(transcript.phase == .stopped)
        #expect(server.requests.isEmpty)
        await session.close()
    }

    @Test func unauthenticatedAsksForSignInAndKeepsTheCache() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in
            try StubServer.Answer.error(401, code: "unauthenticated")
        }
        let profile = ServerProfile(name: "s", url: server.url)
        await cache.saveAgents(listing([summary("c1", "one")]), server: profile.id)
        await cache.saveQuestions([question("q1")], server: profile.id)

        let session = try await makeSession(server, profile, cache)
        session.resume()
        #expect(await waitUntil { session.problem == .signInNeeded })
        #expect(
            await waitUntil {
                session.agents.state == .stopped && session.questions.state == .stopped
            })
        #expect(!session.isOnline)
        #expect(session.agents.tree.agent("c1")?.name == "one")
        #expect(session.questions.questions.map(\.id) == ["q1"])
        #expect(await cache.agents(server: profile.id) != nil)
        #expect(await cache.questions(server: profile.id) != nil)
        await session.close()
    }

    @Test func anEpochMismatchNamesBothSides() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                var answer = try StubServer.Answer.unary(listing([]))
                answer.headers["Rafiki-Protocol"] = "42"
                return answer
            }
            var answer = try StubServer.Answer.stream([Rafiki_V1_QuestionChange](), .silent)
            answer.headers["Rafiki-Protocol"] = "42"
            return answer
        }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(server, profile, cache)
        session.resume()
        #expect(
            await waitUntil {
                session.problem == .versionMismatch(.epoch(app: RafikiProtocol.epoch, daemon: 42))
            })
        #expect(
            await waitUntil {
                session.agents.state == .stopped && session.questions.state == .stopped
            })
        #expect(!session.isOnline)
        await session.close()
    }

    @Test func anEpochMismatchWithoutADaemonEpochNamesTheAppSide() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                var answer = try StubServer.Answer.unary(listing([]))
                answer.headers.removeValue(forKey: "Rafiki-Protocol")
                return answer
            }
            return try StubServer.Answer.stream([snapshotEnd()], .silent)
        }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(server, profile, cache)
        session.resume()
        #expect(
            await waitUntil {
                session.problem == .versionMismatch(.epoch(app: RafikiProtocol.epoch, daemon: nil))
            })
        await session.close()
    }

    /// A server that raised its minimum answers every call with this refusal.
    @Test func aServerThatRefusesThisAppsLevelStopsTheSession() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let server = try await StubServer { _ in
            try .error(400, code: "failed_precondition", reason: "protocol_mismatch")
        }
        let session = try await makeSession(
            server, ServerProfile(name: "s", url: server.url), DiskCache(root: root))
        session.resume()
        #expect(await waitUntil { session.problem == .versionMismatch(.appTooOld) })
        await session.close()
    }

    @Test func aMissingAgentIsNotASessionProblem() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in
            if isMethod(request, "getchild") {
                return try StubServer.Answer.error(404, code: "not_found")
            }
            if isMethod(request, "listchildren") {
                return try StubServer.Answer.unary(listing([]))
            }
            if isMethod(request, "streamevents") {
                return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
            }
            if isMethod(request, "watchquestions") {
                return try StubServer.Answer.stream([snapshotEnd()], .silent)
            }
            return try StubServer.Answer.unary(Rafiki_V1_GetHistoryResponse())
        }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(server, profile, cache)
        let transcript = await session.openTranscript("ghost")
        session.resume()
        #expect(
            await waitUntil {
                session.agents.state == .live && session.questions.state == .live
            })
        #expect(
            await waitUntil {
                if case .failed = transcript.phase { return true }
                return false
            })
        #expect(session.problem == nil)
        #expect(session.isOnline)
        guard case .failed(let error) = transcript.phase else {
            Issue.record("the transcript did not fail")
            await session.close()
            return
        }
        #expect(error.kind == .other(.notFound))
        await session.close()
        let ghostURL = serverDirectory(root: root, server: profile.id)
            .appending(path: "transcripts").appending(path: "ghost.pb")
        #expect(!FileManager.default.fileExists(atPath: ghostURL.path(percentEncoded: false)))
    }

    @Test func resumeRestartsStoresAndTranscripts() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in try liveHandler(request) }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(server, profile, cache)
        let transcript = await session.openTranscript("c1")
        #expect(server.requests.isEmpty)

        session.resume()
        #expect(
            await waitUntil {
                session.agents.state == .live && session.questions.state == .live
                    && transcript.phase == .live
            })
        #expect(count(server, "listchildren") == 1)
        #expect(count(server, "watchquestions") == 1)
        #expect(count(server, "getchild") == 1)

        session.resume()
        #expect(
            await waitUntil {
                count(server, "listchildren") >= 2 && count(server, "watchquestions") >= 2
                    && count(server, "getchild") >= 2
            })
        #expect(await waitUntil { transcript.phase == .live })
        #expect(session.problem == nil)
        await session.close()
    }

    @Test func aBurstOfResumesRunsOnce() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in try liveHandler(request) }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(
            server, profile, cache, resumeDelay: .milliseconds(120))

        for _ in 0..<5 {
            session.resume()
        }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(server.requests.isEmpty)
        #expect(await waitUntil { count(server, "listchildren") >= 1 })
        #expect(await waitUntil { count(server, "watchquestions") >= 1 })
        try? await Task.sleep(for: .milliseconds(160))
        #expect(count(server, "listchildren") == 1)
        #expect(count(server, "watchquestions") == 1)

        session.resume()
        #expect(await waitUntil { count(server, "listchildren") >= 2 })
        try? await Task.sleep(for: .milliseconds(160))
        #expect(count(server, "listchildren") == 2)
        #expect(count(server, "watchquestions") == 2)
        await session.close()
    }

    @Test func aChangeIsSavedOnce() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let rounds = Mutex(0)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                let round = rounds.withLock {
                    $0 += 1
                    return $0
                }
                let ids = (1...min(round, 4)).map { "c\($0)" }
                return try StubServer.Answer.unary(listing(ids.map { summary($0) }))
            }
            return try liveHandler(request)
        }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(
            server, profile, cache, resumeDelay: .milliseconds(10),
            saveDelay: .milliseconds(1500))
        session.resume()
        #expect(
            await waitUntil {
                session.agents.state == .live && session.questions.state == .live
            })
        let agentsURL = serverDirectory(root: root, server: profile.id)
            .appending(path: "agents.pb")
        let path = agentsURL.path(percentEncoded: false)

        await session.agents.refresh()
        try? await Task.sleep(for: .milliseconds(250))
        #expect(!FileManager.default.fileExists(atPath: path))
        await session.agents.refresh()
        try? await Task.sleep(for: .milliseconds(200))
        #expect(!FileManager.default.fileExists(atPath: path))
        await session.agents.refresh()
        #expect(session.agents.tree.agent("c4") != nil)

        var seen: Set<Date> = []
        let deadline = ContinuousClock.now + .seconds(10)
        var saved = false
        while ContinuousClock.now < deadline {
            if let values = try? agentsURL.resourceValues(forKeys: [.contentModificationDateKey]),
                let date = values.contentModificationDate
            {
                seen.insert(date)
                if let cached = await cache.agents(server: profile.id),
                    cached.value.children.map(\.childID) == ["c1", "c2", "c3", "c4"]
                {
                    saved = true
                    break
                }
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(saved)
        #expect(seen.count == 1)
        let savedAt = seen.first
        try? await Task.sleep(for: .milliseconds(1700))
        let later = try? agentsURL.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        #expect(later == savedAt)
        await session.close()
    }

    @Test func nothingIsSavedAfterClose() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in try liveHandler(request) }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(
            server, profile, cache, resumeDelay: .milliseconds(10),
            saveDelay: .milliseconds(150))
        let transcript = await session.openTranscript("c1")
        session.resume()
        #expect(
            await waitUntil {
                session.agents.state == .live && session.questions.state == .live
                    && transcript.phase == .live
            })
        await session.agents.refresh()

        await session.close()
        await cache.wipe(server: profile.id)
        #expect(files(under: root).isEmpty)
        try? await Task.sleep(for: .seconds(3))
        #expect(files(under: root).isEmpty)
    }

    @Test func openingTwiceGivesTheSameTranscript() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in
            try StubServer.Answer.error(404, code: "not_found")
        }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(server, profile, cache)
        let first = await session.openTranscript("c1")
        let second = await session.openTranscript("c1")
        #expect(first === second)
        let other = await session.openTranscript("c2")
        #expect(first !== other)
        await session.close()
    }

    @Test func aPathChangeResumesTheSession() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in try liveHandler(request) }
        let profile = ServerProfile(name: "s", url: server.url)
        let (paths, continuation) = AsyncStream<Void>.makeStream()
        let session = try await makeSession(server, profile, cache, paths: paths)
        session.resume()
        #expect(
            await waitUntil {
                session.agents.state == .live && count(server, "listchildren") == 1
            })
        continuation.yield()
        #expect(await waitUntil { count(server, "listchildren") >= 2 })
        await session.close()
        continuation.finish()
    }

    @Test func suspendStopsAndSaves() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in try liveHandler(request) }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(server, profile, cache)
        let transcript = await session.openTranscript("c1")
        session.resume()
        #expect(
            await waitUntil {
                session.agents.state == .live && session.questions.state == .live
                    && transcript.phase == .live
            })

        session.suspend()
        #expect(session.agents.state == .stopped)
        #expect(session.questions.state == .stopped)
        #expect(transcript.phase == .stopped)
        #expect(session.agents.tree.agent("c1") != nil)
        #expect(transcript.transcript.held.count == 1)
        #expect(!session.isOnline)
        #expect(session.cachedAt != nil)

        let deadline = ContinuousClock.now + .seconds(5)
        var savedAgents: Cached<Rafiki_V1_ListChildrenResponse>?
        var savedQuestions: Cached<[Rafiki_V1_Question]>?
        var savedTranscript: Cached<[Rafiki_V1_Event]>?
        while ContinuousClock.now < deadline {
            savedAgents = await cache.agents(server: profile.id)
            savedQuestions = await cache.questions(server: profile.id)
            savedTranscript = await cache.transcript(server: profile.id, childID: "c1")
            if savedAgents != nil, savedQuestions != nil, savedTranscript?.value.count == 1 { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(savedAgents?.value.children.map(\.childID) == ["c1"])
        #expect(savedQuestions != nil)
        #expect(savedTranscript?.value.count == 1)
        await session.close()
    }

    @Test func closeWaitsForTheLastSave() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in try liveHandler(request) }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(
            server, profile, cache, resumeDelay: .milliseconds(10),
            saveDelay: .seconds(30))
        session.resume()
        #expect(await waitUntil { session.agents.state == .live })
        await session.agents.refresh()
        await session.close()
        let saved = await cache.agents(server: profile.id)
        #expect(saved?.value.children.map(\.childID) == ["c1"])
    }

    @Test func aPathChangeAfterSuspendResumesTheSession() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in try liveHandler(request) }
        let profile = ServerProfile(name: "s", url: server.url)
        let (paths, continuation) = AsyncStream<Void>.makeStream()
        let session = try await makeSession(server, profile, cache, paths: paths)
        session.resume()
        #expect(
            await waitUntil {
                session.agents.state == .live && count(server, "listchildren") == 1
            })
        session.suspend()
        #expect(session.agents.state == .stopped)
        session.resume()
        #expect(
            await waitUntil {
                session.agents.state == .live && count(server, "listchildren") == 2
            })
        continuation.yield()
        #expect(await waitUntil { count(server, "listchildren") >= 3 })
        await session.close()
        continuation.finish()
    }

    @Test func anOfflineSuspendLeavesTheAgeAndTheCacheAlone() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in try liveHandler(request) }
        let profile = ServerProfile(name: "s", url: server.url)
        await cache.saveAgents(listing([summary("c1", "one")]), server: profile.id)
        await cache.saveQuestions([question("q1")], server: profile.id)
        await cache.saveTranscript([event(ordinal: 1)], server: profile.id, childID: "c1")
        let directory = serverDirectory(root: root, server: profile.id)
        let agentsURL = directory.appending(path: "agents.pb")
        let questionsURL = directory.appending(path: "questions.pb")
        let transcriptURL = directory.appending(path: "transcripts").appending(path: "c1.pb")
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        for url in [agentsURL, questionsURL, transcriptURL] {
            try FileManager.default.setAttributes(
                [.modificationDate: old], ofItemAtPath: url.path(percentEncoded: false))
        }

        let session = try await makeSession(server, profile, cache)
        let transcript = await session.openTranscript("c1")
        #expect(transcript.transcript.held.count == 1)
        let cachedAt = try #require(session.cachedAt)
        #expect(abs(cachedAt.timeIntervalSince(old)) < 1)
        let ghost = await session.openTranscript("c2")
        #expect(ghost.phase == .stopped)
        session.closeTranscript("c2")
        session.suspend()
        try? await Task.sleep(for: .milliseconds(120))

        #expect(abs((session.cachedAt ?? .distantPast).timeIntervalSince(old)) < 1)
        for url in [agentsURL, questionsURL, transcriptURL] {
            let date = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
            #expect(abs((date ?? .distantPast).timeIntervalSince(old)) < 1)
        }
        let ghostURL = directory.appending(path: "transcripts").appending(path: "c2.pb")
        #expect(!FileManager.default.fileExists(atPath: ghostURL.path(percentEncoded: false)))
        #expect(server.requests.isEmpty)
        await session.close()
    }

    @Test func aSaveSkipsSourcesThatWereNeverLive() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                return try StubServer.Answer.unary(listing([summary("c1", "one")]))
            }
            if isMethod(request, "streamevents") {
                return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
            }
            if isMethod(request, "watchquestions") {
                return try StubServer.Answer.stream([Rafiki_V1_QuestionChange](), .silent)
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let profile = ServerProfile(name: "s", url: server.url)
        await cache.saveQuestions([question("q1")], server: profile.id)
        let directory = serverDirectory(root: root, server: profile.id)
        let agentsURL = directory.appending(path: "agents.pb")
        let questionsURL = directory.appending(path: "questions.pb")
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: old], ofItemAtPath: questionsURL.path(percentEncoded: false))

        let session = try await makeSession(server, profile, cache)
        session.resume()
        #expect(await waitUntil { session.agents.state == .live })
        #expect(session.questions.state != .live)
        session.suspend()

        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if FileManager.default.fileExists(atPath: agentsURL.path(percentEncoded: false)) {
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(FileManager.default.fileExists(atPath: agentsURL.path(percentEncoded: false)))
        let questionsDate = try? questionsURL.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        #expect(abs((questionsDate ?? .distantPast).timeIntervalSince(old)) < 1)
        #expect(await cache.questions(server: profile.id)?.value.map(\.id) == ["q1"])
        await session.close()
    }

    @Test func aNeverLoadedTranscriptIsNotWritten() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in try liveHandler(request) }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(server, profile, cache)
        let transcript = await session.openTranscript("c1")
        #expect(transcript.phase == .stopped)
        session.closeTranscript("c1")
        session.suspend()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(files(under: root).isEmpty)
        await session.close()
    }

    @Test func aResumeWithinTheDebounceSurvivesATerminalFailure() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let calls = Mutex(0)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                let call = calls.withLock {
                    $0 += 1
                    return $0
                }
                if call == 1 {
                    return try StubServer.Answer.unary(listing([summary("c1")]))
                }
                if call == 2 {
                    return try StubServer.Answer.error(401, code: "unauthenticated")
                }
                return try StubServer.Answer.unary(listing([summary("c2")]))
            }
            if isMethod(request, "streamevents") {
                return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
            }
            if isMethod(request, "watchquestions") {
                return try StubServer.Answer.stream([snapshotEnd()], .silent)
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(
            server, profile, cache, resumeDelay: .milliseconds(800))
        session.resume()
        #expect(
            await waitUntil {
                session.agents.state == .live && session.questions.state == .live
            })

        await session.agents.refresh()
        session.resume()
        #expect(await waitUntil { session.problem == .signInNeeded })
        #expect(
            await waitUntil {
                session.problem == nil && session.agents.state == .live
                    && session.agents.tree.agent("c2") != nil
            })
        #expect(calls.withLock { $0 } >= 3)
        await session.close()
    }

    @Test func closeTranscriptCancelsAnInFlightOpen() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in try liveHandler(request) }
        let profile = ServerProfile(name: "s", url: server.url)
        let (entered, enteredContinuation) = AsyncStream<Void>.makeStream()
        let (gate, gateContinuation) = AsyncStream<Void>.makeStream()
        let calls = Mutex(0)
        let loader: @Sendable (String) async -> Cached<[Rafiki_V1_Event]>? = { _ in
            let call = calls.withLock {
                $0 += 1
                return $0
            }
            guard call == 1 else { return nil }
            enteredContinuation.yield()
            var iterator = gate.makeAsyncIterator()
            _ = await iterator.next()
            return Cached(value: [event(ordinal: 1)], savedAt: Date())
        }
        let session = try await makeSession(server, profile, cache, transcriptLoader: loader)
        session.resume()
        #expect(await waitUntil { session.agents.state == .live })

        let opening = Task { await session.openTranscript("c1") }
        var iterator = entered.makeAsyncIterator()
        _ = await iterator.next()
        session.closeTranscript("c1")
        gateContinuation.yield()
        let transcript = await opening.value
        #expect(transcript.phase == .stopped)
        #expect(transcript.transcript.held.isEmpty)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(count(server, "getchild") == 0)

        let again = await session.openTranscript("c1")
        #expect(again !== transcript)
        #expect(await waitUntil { count(server, "getchild") >= 1 && again.phase == .live })
        await session.close()
        enteredContinuation.finish()
        gateContinuation.finish()
    }

    @Test func aCachedTranscriptOlderThanTheOtherCachesSetsTheAge() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in try liveHandler(request) }
        let profile = ServerProfile(name: "s", url: server.url)
        await cache.saveAgents(listing([summary("c1", "one")]), server: profile.id)
        await cache.saveQuestions([question("q1")], server: profile.id)
        await cache.saveTranscript([event(ordinal: 1)], server: profile.id, childID: "c1")
        let transcriptURL = serverDirectory(root: root, server: profile.id)
            .appending(path: "transcripts").appending(path: "c1.pb")
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: old], ofItemAtPath: transcriptURL.path(percentEncoded: false))

        let session = try await makeSession(server, profile, cache)
        #expect(session.cachedAt ?? .distantPast > old)
        let transcript = await session.openTranscript("c1")
        #expect(transcript.transcript.held.count == 1)
        let cachedAt = try #require(session.cachedAt)
        #expect(abs(cachedAt.timeIntervalSince(old)) < 1)
        #expect(server.requests.isEmpty)
        await session.close()
    }

    @Test func aCachedTranscriptAloneSetsTheAge() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in try liveHandler(request) }
        let profile = ServerProfile(name: "s", url: server.url)
        await cache.saveTranscript([event(ordinal: 1)], server: profile.id, childID: "c1")
        let transcriptURL = serverDirectory(root: root, server: profile.id)
            .appending(path: "transcripts").appending(path: "c1.pb")
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: old], ofItemAtPath: transcriptURL.path(percentEncoded: false))

        let session = try await makeSession(server, profile, cache)
        #expect(session.cachedAt == nil)
        let transcript = await session.openTranscript("c1")
        #expect(transcript.transcript.held.count == 1)
        let cachedAt = try #require(session.cachedAt)
        #expect(abs(cachedAt.timeIntervalSince(old)) < 1)
        await session.close()
    }

    @Test func aLostConnectionDatesWhatIsDrawn() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let down = Mutex(false)
        let server = try await StubServer { request in
            if down.withLock({ $0 }) { return .proxyError(503) }
            return try liveHandler(request)
        }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(server, profile, DiskCache(root: root))
        session.resume()
        #expect(await waitUntil { session.isOnline })
        #expect(session.cachedAt == nil)

        down.withLock { $0 = true }
        session.resume()
        #expect(await waitUntil { !session.isOnline && session.cachedAt != nil })
        #expect(session.problem == nil)

        down.withLock { $0 = false }
        #expect(await waitUntil { session.isOnline && session.cachedAt == nil })
        await session.close()
    }

    @Test func aSignInStopFromLiveKeepsAnAge() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let calls = Mutex(0)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                let call = calls.withLock {
                    $0 += 1
                    return $0
                }
                if call == 1 {
                    return try StubServer.Answer.unary(listing([summary("c1")]))
                }
                return try StubServer.Answer.error(401, code: "unauthenticated")
            }
            if isMethod(request, "streamevents") {
                return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
            }
            if isMethod(request, "watchquestions") {
                return try StubServer.Answer.stream([snapshotEnd()], .silent)
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let profile = ServerProfile(name: "s", url: server.url)
        await cache.saveAgents(listing([summary("c1")]), server: profile.id)
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: old],
            ofItemAtPath: serverDirectory(root: root, server: profile.id)
                .appending(path: "agents.pb").path(percentEncoded: false))

        let session = try await makeSession(server, profile, cache)
        session.resume()
        #expect(
            await waitUntil {
                session.agents.state == .live && session.questions.state == .live
                    && session.cachedAt == nil
            })
        await session.agents.refresh()
        #expect(await waitUntil { session.problem == .signInNeeded })
        let cachedAt = try #require(session.cachedAt)
        #expect(abs(cachedAt.timeIntervalSinceNow) < 5)
        #expect(abs(cachedAt.timeIntervalSince(old)) > 1)
        await session.close()
    }

    @Test func aDroppedNonOpenQuestionIsNotRewritten() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in try liveHandler(request) }
        let profile = ServerProfile(name: "s", url: server.url)
        await cache.saveQuestions(
            [question("q1"), question("q2", state: "answered")], server: profile.id)
        let questionsURL = serverDirectory(root: root, server: profile.id)
            .appending(path: "questions.pb")
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes(
            [.modificationDate: old], ofItemAtPath: questionsURL.path(percentEncoded: false))

        let session = try await makeSession(server, profile, cache)
        #expect(session.questions.questions.map(\.id) == ["q1"])
        session.suspend()
        try? await Task.sleep(for: .milliseconds(120))
        let date = try? questionsURL.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        #expect(abs((date ?? .distantPast).timeIntervalSince(old)) < 1)
        #expect(await cache.questions(server: profile.id)?.value.count == 2)
        await session.close()
    }

    @Test func signInNeededSurvivesAResumeUntilAStoreIsLive() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let gate = RequestGate()
        let server = try await StubServer { _ in
            gate.blockIfRequested()
            return try StubServer.Answer.error(401, code: "unauthenticated")
        }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(
            server, profile, cache, resumeDelay: .milliseconds(20))
        session.resume()
        #expect(await waitUntil { session.problem == .signInNeeded })
        gate.startBlocking()
        session.resume()
        #expect(await waitUntil { gate.state.withLock { $0.entered } > 0 })
        #expect(session.problem == .signInNeeded)
        gate.release()
        #expect(await waitUntil { gate.state.withLock { $0.finished } })
        await session.close()
    }

    @Test func epochMismatchSurvivesAResumeUntilAStoreIsLive() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let gate = RequestGate()
        let server = try await StubServer { request in
            gate.blockIfRequested()
            return try epochMismatchAnswer(request)
        }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(
            server, profile, cache, resumeDelay: .milliseconds(20))
        session.resume()
        #expect(
            await waitUntil {
                session.problem == .versionMismatch(.epoch(app: RafikiProtocol.epoch, daemon: 42))
            })
        gate.startBlocking()
        session.resume()
        #expect(await waitUntil { gate.state.withLock { $0.entered } > 0 })
        #expect(session.problem == .versionMismatch(.epoch(app: RafikiProtocol.epoch, daemon: 42)))
        gate.release()
        #expect(await waitUntil { gate.state.withLock { $0.finished } })
        await session.close()
    }

    @Test func signInNeededClearsWhenAStoreReachesLive() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let calls = Mutex(0)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                let call = calls.withLock { value in
                    value += 1
                    return value
                }
                if call == 1 {
                    return try StubServer.Answer.error(401, code: "unauthenticated")
                }
                return try StubServer.Answer.unary(listing([summary("c1")]))
            }
            if isMethod(request, "streamevents") {
                return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
            }
            if isMethod(request, "watchquestions") {
                return try StubServer.Answer.stream([snapshotEnd()], .silent)
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(
            server, profile, cache, resumeDelay: .milliseconds(20))
        session.resume()
        #expect(await waitUntil { session.problem == .signInNeeded })
        session.resume()
        #expect(await waitUntil { session.problem == nil && session.agents.state == .live })
        await session.close()
    }

    @Test func aTransientProblemClearsOnResume() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let calls = Mutex(0)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                let call = calls.withLock { value in
                    value += 1
                    return value
                }
                if call == 1 {
                    return try StubServer.Answer.error(500, code: "internal")
                }
                return try StubServer.Answer.unary(listing([summary("c1")]))
            }
            if isMethod(request, "streamevents") {
                return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
            }
            if isMethod(request, "watchquestions") {
                return try StubServer.Answer.stream([snapshotEnd()], .silent)
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(
            server, profile, cache, resumeDelay: .milliseconds(20))
        session.resume()
        #expect(
            await waitUntil {
                if case .other = session.problem { return true }
                return false
            })
        session.resume()
        #expect(await waitUntil { session.problem == nil && session.agents.state == .live })
        await session.close()
    }

    @Test func aTranscriptOtherFailureLeavesTheSessionOnline() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in
            if isMethod(request, "getchild") {
                return try StubServer.Answer.error(403, code: "permission_denied")
            }
            return try liveHandler(request)
        }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(server, profile, cache)
        let transcript = await session.openTranscript("c1")
        session.resume()
        #expect(
            await waitUntil {
                guard session.agents.state == .live, session.questions.state == .live else {
                    return false
                }
                if case .failed = transcript.phase { return true }
                return false
            })
        guard case .failed(let error) = transcript.phase else {
            Issue.record("the transcript did not fail")
            await session.close()
            return
        }
        #expect(error.kind == .other(.permissionDenied))
        #expect(session.problem == nil)
        #expect(session.isOnline)
        await session.close()
    }

    @Test func aTranscriptSignInRefusalStillAsksForSignIn() async throws {
        let (parent, root) = try temporaryRoot()
        defer { try? FileManager.default.removeItem(at: parent) }
        let cache = DiskCache(root: root)
        let server = try await StubServer { request in
            if isMethod(request, "getchild") {
                return try StubServer.Answer.error(401, code: "unauthenticated")
            }
            return try liveHandler(request)
        }
        let profile = ServerProfile(name: "s", url: server.url)
        let session = try await makeSession(server, profile, cache)
        _ = await session.openTranscript("c1")
        session.resume()
        #expect(await waitUntil { session.problem == .signInNeeded })
        #expect(!session.isOnline)
        await session.close()
    }

}
