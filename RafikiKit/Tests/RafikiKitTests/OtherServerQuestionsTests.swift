import Foundation
import RafikiSDK
import Testing

@testable import RafikiKit

@MainActor
@Suite struct OtherServerQuestionsTests {
    private let home = UUID()
    private let work = UUID()

    nonisolated private func question(_ id: String, turn: String = "operator") -> Rafiki_V1_Question {
        .with {
            $0.id = id
            $0.state = "open"
            $0.turn = turn
            $0.seq = 1
            $0.rev = 1
        }
    }

    private func server(_ questions: [Rafiki_V1_Question]) async throws -> StubServer {
        let changes =
            questions.map { question in
                Rafiki_V1_QuestionChange.with {
                    $0.seq = question.seq
                    $0.upsert = question
                }
            } + [.with { $0.snapshotEnd = true }]
        return try await StubServer { request in
            guard request.method == "WatchQuestions" else { return .proxyError(500) }
            return try .stream(changes, .silent)
        }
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

    private func target(_ id: UUID, _ server: StubServer, token: String = "t")
        -> OtherServerQuestions.Target
    {
        .init(server: id, url: server.url, token: token)
    }

    @Test func eachServerCountsWhatAwaitsTheOperator() async throws {
        let first = try await server([question("a"), question("b"), question("c", turn: "asker")])
        let second = try await server([question("d")])
        let others = OtherServerQuestions()
        await others.watch([target(home, first), target(work, second)]) { _ in [] }
        #expect(await waitUntil { others.count(for: home) == 2 && others.count(for: work) == 1 })
        #expect(others.count(for: UUID()) == nil)
        #expect((first.requests + second.requests).allSatisfy { $0.method == "WatchQuestions" })
        others.pause()
    }

    @Test func heldQuestionsCountUntilTheStreamIsLive() async throws {
        let silent = try await StubServer { _ in
            try .stream([Rafiki_V1_QuestionChange](), .silent)
        }
        let others = OtherServerQuestions()
        await others.watch([target(home, silent)]) { _ in [question("a")] }
        #expect(others.count(for: home) == 1)
        others.pause()
        #expect(others.count(for: home) == 1)
    }

    @Test func aStreamStaysOpenUntilItsServerLeavesOrItsTokenChanges() async throws {
        let first = try await server([question("a")])
        let others = OtherServerQuestions()
        await others.watch([target(home, first)]) { _ in [] }
        #expect(await waitUntil { others.count(for: home) == 1 })
        await others.watch([target(home, first)]) { _ in [] }
        #expect(others.count(for: home) == 1)
        #expect(first.requests.count == 1)
        await others.watch([target(home, first, token: "new")]) { _ in [] }
        #expect(await waitUntil { first.requests.count == 2 })
        await others.watch([]) { _ in [] }
        #expect(others.count(for: home) == nil)
    }

    @Test func aServerThatRefusesTheTokenHasNoCount() async throws {
        let refusing = try await StubServer { _ in try .error(401, code: "unauthenticated") }
        let others = OtherServerQuestions()
        await others.watch([target(home, refusing)]) { _ in [question("a")] }
        #expect(await waitUntil { others.count(for: home) == nil })
    }

    @Test func nothingIsOpenedWhilePaused() async throws {
        let first = try await server([question("a")])
        let others = OtherServerQuestions()
        others.pause()
        await others.watch([target(home, first)]) { _ in [] }
        try await Task.sleep(for: .milliseconds(100))
        #expect(first.requests.isEmpty)
        others.resume()
        #expect(await waitUntil { others.count(for: home) == 1 })
        others.pause()
    }
}
