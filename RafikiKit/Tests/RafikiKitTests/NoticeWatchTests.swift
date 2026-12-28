import Foundation
import RafikiSDK
import Synchronization
import Testing

@testable import RafikiKit

@MainActor @Suite struct NoticeWatchTests {
    private final class Heard {
        var ids: [String] = []
    }

    private nonisolated static func notice(_ id: String) -> Rafiki_V1_NoticeEvent {
        .with { $0.notice = .with { $0.id = id } }
    }

    private func wait(_ condition: () throws -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(8)
        while try !condition(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try condition())
    }

    @Test func goesOnWhereTheLastStreamEnded() async throws {
        let opened = Mutex(0)
        let daemon = try await StubServer { request in
            guard request.method == "WatchNotices" else { return try .unary(Rafiki_V1_SeeNoticeResponse()) }
            switch opened.withLock({
                $0 += 1
                return $0
            }) {
            case 1:
                let start = Rafiki_V1_NoticeEvent.with {
                    $0.heartbeat = true
                    $0.startID = "n_0"
                }
                return try .stream([start], .eof)
            case 2: return try .stream([Self.notice("n_1"), Self.notice("n_1"), Self.notice("n_2")], .eof)
            default: return try .stream([Rafiki_V1_NoticeEvent.with { $0.heartbeat = true }], .silent)
            }
        }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let heard = Heard()
        let watch = NoticeWatch(client: client) { heard.ids.append($0.id) }
        watch.start()
        try await wait { daemon.requests.count == 3 }
        #expect(heard.ids == ["n_1", "n_2"])
        let asked = try daemon.requests.map { try $0.message(Rafiki_V1_WatchNoticesRequest.self).afterID }
        #expect(asked == ["", "n_0", "n_2"])

        watch.saw(.with { $0.id = "n_2" })
        try await wait { daemon.requests.last?.method == "SeeNotice" }
        watch.stop()
    }

    @Test func stopsForAServerThatDoesNotKnowTheCall() async throws {
        let daemon = try await StubServer { _ in try .error(404, code: "unimplemented") }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let watch = NoticeWatch(client: client) { _ in }
        watch.start()
        try await wait { !daemon.requests.isEmpty }
        try await Task.sleep(for: .milliseconds(1300))
        #expect(daemon.requests.count == 1)
        watch.stop()
    }
}
