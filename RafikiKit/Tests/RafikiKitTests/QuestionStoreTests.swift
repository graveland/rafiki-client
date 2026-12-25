import Foundation
import Network
import RafikiSDK
import SwiftProtobuf
import Testing
import os

@testable import RafikiKit

/// A watch stream whose snapshot end arrives first and whose heartbeats arrive
/// at a fixed interval, so the idle window can be tested without waiting for
/// the daemon's own heartbeat cadence.
private final class TimedWatchServer: Sendable {
    private let listener: NWListener
    private let queue: DispatchQueue
    private let heartbeats: Int
    private let interval: Duration
    private let count = OSAllocatedUnfairLock(initialState: 0)

    init(heartbeats: Int, interval: Duration) async throws {
        self.heartbeats = heartbeats
        self.interval = interval
        self.queue = DispatchQueue(label: "timed.watch")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { state in
                if case .ready = state {
                    listener.stateUpdateHandler = nil
                    ready.resume()
                }
            }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }

    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }
    var requests: Int { count.withLock { $0 } }

    private func accept(_ connection: NWConnection) {
        count.withLock { $0 += 1 }
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) {
            [weak self] data, _, done, error in
            guard let self else { return }
            let buffer = buffer + (data ?? Data())
            if let needed = Self.requestLength(buffer), buffer.count >= needed {
                self.respond(connection)
            } else if !done && error == nil {
                self.read(connection, buffer)
            }
        }
    }

    private static func requestLength(_ buffer: Data) -> Int? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)),
            let head = String(data: buffer[..<end.lowerBound], encoding: .utf8)
        else { return nil }
        var contentLength = 0
        for line in head.components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].lowercased()
            if name == "content-length" {
                contentLength =
                    Int(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
                    ?? 0
            }
        }
        return buffer.distance(from: buffer.startIndex, to: end.upperBound) + contentLength
    }

    private func respond(_ connection: NWConnection) {
        var head = "HTTP/1.1 200 Stub\r\nConnection: close\r\n"
        head += "Content-Type: application/connect+proto\r\n"
        head += "Rafiki-Protocol: \(RafikiProtocol.epoch)\r\n"
        head += "Date: Thu, 24 Dec 2026 12:00:00 GMT\r\n\r\n"
        connection.send(
            content: Data(head.utf8) + Self.snapshotEnd,
            contentContext: .defaultMessage,
            isComplete: false,
            completion: .contentProcessed { [weak self] _ in
                guard let self else { return }
                self.sendHeartbeats(connection, remaining: self.heartbeats)
            })
    }

    private func sendHeartbeats(_ connection: NWConnection, remaining: Int) {
        guard remaining > 0 else {
            waitForClose(connection)
            return
        }
        let seconds =
            Double(interval.components.seconds)
            + Double(interval.components.attoseconds) / 1e18
        queue.asyncAfter(deadline: .now() + max(0, seconds)) { [weak self] in
            guard let self else { return }
            connection.send(
                content: Self.heartbeat,
                contentContext: .defaultMessage,
                isComplete: false,
                completion: .contentProcessed { _ in
                    self.sendHeartbeats(connection, remaining: remaining - 1)
                })
        }
    }

    private func waitForClose(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in
            connection.cancel()
        }
    }

    private static let snapshotEnd: Data = {
        var change = Rafiki_V1_QuestionChange()
        change.snapshotEnd = true
        return envelope(0, try! change.serializedData())
    }()

    private static let heartbeat: Data = {
        var change = Rafiki_V1_QuestionChange()
        change.heartbeat = true
        return envelope(0, try! change.serializedData())
    }()

    private static func envelope(_ flags: UInt8, _ body: Data) -> Data {
        var length = UInt32(body.count).bigEndian
        return Data([flags]) + Data(bytes: &length, count: 4) + body
    }
}

@MainActor
@Suite struct QuestionStoreTests {
    nonisolated private func stamp(_ date: Date) -> Google_Protobuf_Timestamp {
        var value = Google_Protobuf_Timestamp()
        let seconds = date.timeIntervalSince1970
        let whole = Int64(seconds.rounded(.down))
        value.seconds = whole
        value.nanos = Int32(((seconds - Double(whole)) * 1_000_000_000).rounded())
        return value
    }

    nonisolated private func question(
        id: String = "q1",
        state: String = "open",
        turn: String = "operator",
        seq: Int64 = 1,
        rev: Int64 = 1,
        title: String = "Which file?",
        groupID: String = "",
        recommended: String = "",
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) -> Rafiki_V1_Question {
        Rafiki_V1_Question.with { value in
            value.id = id
            value.state = state
            value.turn = turn
            value.seq = seq
            value.rev = rev
            value.title = title
            value.groupID = groupID
            value.recommended = recommended
            if let createdAt { value.createdAt = stamp(createdAt) }
            if let updatedAt { value.updatedAt = stamp(updatedAt) }
        }
    }

    nonisolated private func upsert(_ question: Rafiki_V1_Question, seq: Int64? = nil)
        -> Rafiki_V1_QuestionChange
    {
        Rafiki_V1_QuestionChange.with { change in
            change.seq = seq ?? question.seq
            change.upsert = question
        }
    }

    nonisolated private func removal(_ id: String = "q1", seq: Int64) -> Rafiki_V1_QuestionChange {
        Rafiki_V1_QuestionChange.with { change in
            change.seq = seq
            change.removedID = id
        }
    }

    nonisolated private func snapshotEnd() -> Rafiki_V1_QuestionChange {
        Rafiki_V1_QuestionChange.with { $0.snapshotEnd = true }
    }

    nonisolated private func heartbeat() -> Rafiki_V1_QuestionChange {
        Rafiki_V1_QuestionChange.with { $0.heartbeat = true }
    }

    private func client(_ server: StubServer, timeout: TimeInterval = 30) throws -> RafikiClient {
        try RafikiClient(baseURL: server.url, token: "t", unaryTimeout: timeout)
    }

    private func ids(_ questions: [Rafiki_V1_Question]) -> [String] {
        questions.map(\.id)
    }

    private func waitUntil(
        _ timeout: Duration = .seconds(5), _ condition: () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test func nothingShowsBeforeTheSnapshotEnds() async throws {
        let question = question(seq: 1, title: "buffered")
        let server = try await StubServer { request in
            guard request.method == "WatchQuestions" else { return .proxyError(500) }
            return try .stream([upsert(question)], .silent)
        }
        let store = QuestionStore(client: try client(server))
        store.start()
        #expect(
            await waitUntil {
                server.requests.contains { $0.method == "WatchQuestions" }
            })
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.questions.isEmpty)
        #expect(store.state == .connecting)
        store.stop()
    }

    @Test func aQuestionAnsweredWhileAwayDisappears() async throws {
        let first = question(id: "q1", seq: 2)
        let held = [question(id: "q1", seq: 1), question(id: "q2", seq: 1)]
        let server = try await StubServer { request in
            guard request.method == "WatchQuestions" else { return .proxyError(500) }
            return try .stream([upsert(first), snapshotEnd()], .silent)
        }
        let store = QuestionStore(client: try client(server), held: held)
        store.start()
        #expect(await waitUntil { store.state == .live })
        #expect(ids(store.questions) == ["q1"])
        store.stop()
    }

    @Test func aChangeInsideTheSnapshotWins() async throws {
        let older = question(seq: 1, title: "snapshot")
        let newer = question(seq: 2, title: "newer")
        let server = try await StubServer { request in
            guard request.method == "WatchQuestions" else { return .proxyError(500) }
            return try .stream([upsert(older), upsert(newer), snapshotEnd()], .silent)
        }
        let store = QuestionStore(client: try client(server))
        store.start()
        #expect(await waitUntil { store.state == .live })
        #expect(store.questions.first?.title == "newer")
        store.stop()
    }

    @Test func aLateUpsertDoesNotReviveARemovedQuestion() async throws {
        let watchCount = OSAllocatedUnfairLock(initialState: 0)
        let late = question(id: "q1", seq: 5, title: "late")
        let server = try await StubServer { request in
            guard request.method == "WatchQuestions" else { return .proxyError(500) }
            let count = watchCount.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 {
                return try .stream(
                    [
                        upsert(question(id: "q1", seq: 5)),
                        snapshotEnd(),
                        removal("q1", seq: 6),
                        upsert(late),
                    ], .end)
            }
            return try .stream(
                [upsert(late), snapshotEnd(), upsert(late)], .silent)
        }
        let store = QuestionStore(client: try client(server))
        store.start()
        #expect(
            await waitUntil(.seconds(4)) {
                watchCount.withLock { $0 } >= 2 && store.state == .live
            })
        #expect(store.questions.isEmpty)
        store.stop()
    }

    @Test func heartbeatsKeepItLive() async throws {
        let server = try await TimedWatchServer(
            heartbeats: 6, interval: .milliseconds(100))
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = QuestionStore(client: client, held: [], idle: .milliseconds(200))
        store.start()
        #expect(await waitUntil { store.state == .live })
        try await Task.sleep(for: .milliseconds(650))
        #expect(store.state == .live)
        #expect(server.requests == 1)
        store.stop()
    }

    @Test func silenceReconnects() async throws {
        let watchCount = OSAllocatedUnfairLock(initialState: 0)
        let server = try await StubServer { request in
            guard request.method == "WatchQuestions" else { return .proxyError(500) }
            watchCount.withLock { $0 += 1 }
            return try .stream([snapshotEnd()], .silent)
        }
        let store = QuestionStore(
            client: try client(server), held: [], idle: .milliseconds(150))
        store.start()
        #expect(await waitUntil(.seconds(2)) { store.state == .reconnecting(attempt: 1) })
        #expect(await waitUntil(.seconds(3)) { watchCount.withLock { $0 } >= 2 })
        store.stop()
    }

    @Test func aStaleAnswerReloadsAndReports() async throws {
        let original = question(id: "q1", seq: 1, rev: 1, title: "old")
        let updated = question(id: "q1", seq: 2, rev: 2, title: "new")
        let answerCount = OSAllocatedUnfairLock(initialState: 0)
        let getCount = OSAllocatedUnfairLock(initialState: 0)
        let server = try await StubServer { request in
            switch request.method {
            case "AnswerQuestion":
                answerCount.withLock { $0 += 1 }
                return try .error(409, code: "failed_precondition", reason: "question_stale")
            case "GetQuestion":
                getCount.withLock { $0 += 1 }
                let body = try request.message(Rafiki_V1_GetQuestionRequest.self)
                guard body.id == "q1" else {
                    return try .error(404, code: "not_found")
                }
                return try .unary(Rafiki_V1_GetQuestionResponse.with { $0.question = updated })
            default:
                return .proxyError(500)
            }
        }
        let store = QuestionStore(client: try client(server), held: [original])
        do {
            try await store.answer(id: "q1", rev: 1, key: "a", text: "")
            Issue.record("a stale answer should throw")
        } catch {
            #expect(error == .changed(updated))
        }
        #expect(store.questions.first?.rev == 2)
        #expect(store.questions.first?.title == "new")
        #expect(answerCount.withLock { $0 } == 1)
        #expect(getCount.withLock { $0 } == 1)
    }

    @Test func anAnswerIsSentOnce() async throws {
        let answerCount = OSAllocatedUnfairLock(initialState: 0)
        let server = try await StubServer { request in
            guard request.method == "AnswerQuestion" else { return .proxyError(500) }
            answerCount.withLock { $0 += 1 }
            return try .error(503, code: "unavailable")
        }
        let store = QuestionStore(client: try client(server), held: [question()])
        var caught: QuestionActionError?
        do {
            try await store.answer(id: "q1", rev: 1, key: "a", text: "")
        } catch {
            caught = error
        }
        guard case .uncertain(let rafiki)? = caught else {
            Issue.record("a 503 should be uncertain, got \(String(describing: caught))")
            return
        }
        #expect(rafiki.kind == .unavailable)
        try await Task.sleep(for: .milliseconds(300))
        #expect(answerCount.withLock { $0 } == 1)
    }

    @Test func aLostReplyIsUncertain() async throws {
        let replyCount = OSAllocatedUnfairLock(initialState: 0)
        let server = try await StubServer { request in
            guard request.method == "ReplyQuestion" else { return .proxyError(500) }
            replyCount.withLock { $0 += 1 }
            return .proxyError(503)
        }
        let store = QuestionStore(client: try client(server), held: [question()])
        var caught: QuestionActionError?
        do {
            try await store.reply(id: "q1", rev: 1, text: "hello")
        } catch {
            caught = error
        }
        guard case .uncertain(let rafiki)? = caught else {
            Issue.record("a lost reply should be uncertain, got \(String(describing: caught))")
            return
        }
        #expect(rafiki.kind == .unavailable)
        #expect(replyCount.withLock { $0 } == 1)
    }

    @Test func aGroupSendsExactlyTheListedRevisions() async throws {
        let sent = OSAllocatedUnfairLock<Rafiki_V1_AnswerGroupRequest?>(initialState: nil)
        let server = try await StubServer { request in
            guard request.method == "AnswerGroup" else { return .proxyError(500) }
            let body = try request.message(Rafiki_V1_AnswerGroupRequest.self)
            sent.withLock { $0 = body }
            return try .unary(Rafiki_V1_AnswerGroupResponse())
        }
        let held = [
            question(id: "q1", seq: 1, rev: 7, groupID: "g1", recommended: "a"),
            question(id: "q2", seq: 2, rev: 9, groupID: "g1", recommended: "b"),
            question(id: "q3", seq: 3, rev: 1, groupID: "g1", recommended: "c"),
        ]
        let store = QuestionStore(client: try client(server), held: held)
        let items = [
            Rafiki_V1_QuestionRev.with {
                $0.id = "q1"
                $0.rev = 2
            },
            Rafiki_V1_QuestionRev.with {
                $0.id = "q2"
                $0.rev = 5
            },
        ]
        try await store.acceptGroup("g1", items: items)
        let request = sent.withLock { $0 }
        #expect(request?.groupID == "g1")
        #expect(request?.items.map { "\($0.id)@\($0.rev)" } == ["q1@2", "q2@5"])
    }

    @Test func aNewQuestionIsAnnouncedOnce() async throws {
        let when = Date()
        let fresh = question(id: "q1", seq: 1, rev: 1, createdAt: when, updatedAt: when)
        let edited = question(
            id: "q1", seq: 2, rev: 1, title: "edited", createdAt: when, updatedAt: when)
        let announced = OSAllocatedUnfairLock<[[String]]>(initialState: [])
        let server = try await StubServer { request in
            guard request.method == "WatchQuestions" else { return .proxyError(500) }
            return try .stream([snapshotEnd(), upsert(fresh), upsert(edited)], .silent)
        }
        let store = QuestionStore(client: try client(server))
        store.onNewlyActionable = { questions in
            announced.withLock { value in
                value.append(questions.map(\.id))
            }
        }
        store.start()
        #expect(
            await waitUntil(.seconds(2)) {
                announced.withLock { !$0.isEmpty } && store.state == .live
            })
        try await Task.sleep(for: .milliseconds(100))
        #expect(announced.withLock { $0 } == [["q1"]])
        store.stop()
    }

    @Test func heldQuestionsAreNotAnnounced() async throws {
        let when = Date()
        let heldQuestion = question(
            id: "q1", seq: 1, rev: 1, createdAt: when, updatedAt: when)
        let announced = OSAllocatedUnfairLock<[[String]]>(initialState: [])
        let server = try await StubServer { request in
            guard request.method == "WatchQuestions" else { return .proxyError(500) }
            return try .stream([upsert(heldQuestion), snapshotEnd()], .silent)
        }
        let store = QuestionStore(client: try client(server), held: [heldQuestion])
        store.onNewlyActionable = { questions in
            announced.withLock { value in
                value.append(questions.map(\.id))
            }
        }
        store.start()
        #expect(await waitUntil(.seconds(2)) { store.state == .live })
        try await Task.sleep(for: .milliseconds(100))
        #expect(announced.withLock { $0 }.isEmpty)
        store.stop()
    }

    @Test func resourceExhaustedReconnectsIntoAFreshSnapshot() async throws {
        let watchCount = OSAllocatedUnfairLock(initialState: 0)
        let question = question(id: "q1", seq: 1)
        let server = try await StubServer { request in
            guard request.method == "WatchQuestions" else { return .proxyError(500) }
            let count = watchCount.withLock { value -> Int in
                value += 1
                return value
            }
            if count == 1 {
                var answer = StubServer.Answer()
                answer.headers["Content-Type"] = "application/connect+proto"
                var change = Rafiki_V1_QuestionChange()
                change.snapshotEnd = true
                let error = Data(
                    #"{"error":{"code":"resource_exhausted","message":"watch fell behind; reconnect"}}"#
                        .utf8)
                answer.body =
                    StubServer.Answer.envelope(0, try change.serializedData())
                    + StubServer.Answer.envelope(2, error)
                return answer
            }
            return try .stream([upsert(question), snapshotEnd()], .silent)
        }
        let store = QuestionStore(client: try client(server))
        store.start()
        #expect(
            await waitUntil(.seconds(4)) {
                watchCount.withLock { $0 } >= 2 && store.state == .live
            })
        #expect(store.questions.first?.id == "q1")
        store.stop()
    }

    @Test func stopCancelsTheLoopWithoutAStateWrite() async throws {
        let server = try await StubServer { request in
            guard request.method == "WatchQuestions" else { return .proxyError(500) }
            return try .stream([snapshotEnd()], .silent)
        }
        let store = QuestionStore(client: try client(server))
        store.start()
        #expect(await waitUntil { store.state == .live })
        store.stop()
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.state == .stopped)
        store.start()
        #expect(await waitUntil { store.state == .live })
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.state == .live)
        store.stop()
    }

    @Test func releasingTheStoreCancelsItsStream() async throws {
        let server = try await StubServer { request in
            guard request.method == "WatchQuestions" else { return .proxyError(500) }
            return try .stream([snapshotEnd()], .silent)
        }
        var store: QuestionStore? = QuestionStore(client: try client(server))
        store?.start()
        #expect(await waitUntil { store?.state == .live })
        store = nil
        #expect(await waitUntil(.seconds(3)) { server.abandoned >= 1 })
    }

    @Test func aWithdrawSendsTheExpectRev() async throws {
        let sent = OSAllocatedUnfairLock<Rafiki_V1_WithdrawQuestionRequest?>(initialState: nil)
        let withdrawn = question(id: "q1", state: "withdrawn", seq: 2, rev: 4)
        let server = try await StubServer { request in
            guard request.method == "WithdrawQuestion" else { return .proxyError(500) }
            let body = try request.message(Rafiki_V1_WithdrawQuestionRequest.self)
            sent.withLock { $0 = body }
            return try .unary(
                Rafiki_V1_WithdrawQuestionResponse.with { $0.question = withdrawn })
        }
        let store = QuestionStore(
            client: try client(server), held: [question(id: "q1", seq: 1, rev: 4)])
        try await store.withdraw(id: "q1", rev: 4)
        #expect(sent.withLock { $0 }?.expectRev == 4)
        #expect(store.questions.isEmpty)
    }

    @Test func aGroupConflictReloadsEachItemAndReportsTheFirstChange() async throws {
        let getCount = OSAllocatedUnfairLock(initialState: 0)
        let first = question(id: "q1", seq: 2, rev: 2)
        let second = question(id: "q2", seq: 6, rev: 6)
        let server = try await StubServer { request in
            switch request.method {
            case "AnswerGroup":
                return try .error(409, code: "failed_precondition", reason: "question_group")
            case "GetQuestion":
                getCount.withLock { $0 += 1 }
                let body = try request.message(Rafiki_V1_GetQuestionRequest.self)
                let question = body.id == "q1" ? first : second
                return try .unary(
                    Rafiki_V1_GetQuestionResponse.with { $0.question = question })
            default:
                return .proxyError(500)
            }
        }
        let held = [
            question(id: "q1", seq: 1, rev: 1, groupID: "g1", recommended: "a"),
            question(id: "q2", seq: 2, rev: 5, groupID: "g1", recommended: "b"),
        ]
        let store = QuestionStore(client: try client(server), held: held)
        let items = [
            Rafiki_V1_QuestionRev.with {
                $0.id = "q1"
                $0.rev = 2
            },
            Rafiki_V1_QuestionRev.with {
                $0.id = "q2"
                $0.rev = 5
            },
        ]
        do {
            try await store.acceptGroup("g1", items: items)
            Issue.record("a group conflict should throw")
        } catch {
            #expect(error == .changed(second))
        }
        #expect(getCount.withLock { $0 } == 2)
        #expect(store.questions.first { $0.id == "q1" }?.rev == 2)
        #expect(store.questions.first { $0.id == "q2" }?.rev == 6)
    }
}
