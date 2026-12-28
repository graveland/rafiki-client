import Foundation
import RafikiSDK
import Synchronization
import Testing

@testable import RafikiKit

@MainActor @Suite struct NoticeStoreTests {
    private final class Heard {
        var new: [String] = []
        var closed: [String] = []
    }

    private nonisolated static func notice(
        _ id: String, _ kind: String = "result", agent: String = "a"
    ) -> Rafiki_V1_NoticeEvent {
        .with {
            $0.notice = .with {
                $0.id = id
                $0.kind = kind
                $0.agentID = agent
            }
        }
    }
    private nonisolated static let beat = Rafiki_V1_NoticeEvent.with { $0.heartbeat = true }
    private nonisolated static func closed(_ id: String) -> Rafiki_V1_NoticeEvent { .with { $0.closed = id } }

    private func wait(_ condition: () throws -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(8)
        while try !condition(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try condition())
    }

    @Test func keepsTheOpenOnesAcrossStreams() async throws {
        let opened = Mutex(0)
        let daemon = try await StubServer { request in
            guard request.method == "WatchNotices" else { return try .unary(Rafiki_V1_SeeNoticeResponse()) }
            let first = opened.withLock {
                $0 += 1
                return $0 == 1
            }
            if first {
                return try .stream(
                    [
                        Self.notice("n_1"), Self.notice("n_2", "trouble"), Self.beat,
                        Self.notice("n_3", agent: "b"),
                        Self.closed("n_1"), Self.beat,
                    ], .eof)
            }
            return try .stream(
                [
                    Self.notice("n_3", agent: "b"), Self.notice("n_4", "notice", agent: "b"),
                    Self.notice("n_5"),
                    Self.beat,
                ], .silent)
        }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let heard = Heard()
        let store = NoticeStore(client: client)
        store.onNew = { heard.new.append($0.id) }
        store.onClosed = { heard.closed.append($0) }
        store.start()
        try await wait { heard.new.count == 3 }
        #expect(heard.new == ["n_3", "n_4", "n_5"], "what was there at the start is not new")
        #expect(heard.closed == ["n_1", "n_2"], "also what closed while there was no stream")
        #expect(store.isLive && store.results.map(\.id) == ["n_5", "n_3"])

        store.see(agent: "b")
        #expect(store.open.map(\.id) == ["n_5"])
        try await wait { daemon.requests.count { $0.method == "SeeNotice" } == 2 }
        store.stop()
        #expect(!store.isLive)
    }

    @Test func stopsForAServerThatDoesNotKnowTheCall() async throws {
        let daemon = try await StubServer { _ in try .error(404, code: "unimplemented") }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let store = NoticeStore(client: client)
        store.start()
        try await wait { !daemon.requests.isEmpty }
        try await Task.sleep(for: .milliseconds(1300))
        #expect(daemon.requests.count == 1 && !store.isLive)
        store.stop()
    }
}
