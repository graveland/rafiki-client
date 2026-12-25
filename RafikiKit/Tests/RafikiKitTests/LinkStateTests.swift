import Foundation
import RafikiSDK
import Testing

@testable import RafikiKit

@Suite struct LinkStateTests {
    private func failure(_ answer: StubServer.Answer) async throws -> RafikiError {
        let server = try await StubServer { _ in answer }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        do {
            _ = try await client.call { await $0.listChildren(request: .init()) }
        } catch let error as RafikiError {
            return error
        }
        throw CancellationError()
    }

    @Test func aRestartingDaemonIsRetryable() async throws {
        #expect(try await failure(.proxyError(503)).isRetryable)
        #expect(try await failure(.error(504, code: "deadline_exceeded")).isRetryable)
    }

    @Test func aRefusalIsNot() async throws {
        #expect(try await failure(.error(401, code: "unauthenticated")).isRetryable == false)
        #expect(try await failure(.error(404, code: "not_found")).isRetryable == false)
    }

    @Test func backoffGrowsToItsCap() {
        var backoff = Backoff(initial: .milliseconds(100), max: .milliseconds(400))
        for base in [100, 200, 400, 400] {
            let wait = backoff.next()
            #expect(wait >= .milliseconds(base * 8 / 10) && wait <= .milliseconds(base * 12 / 10))
        }
        backoff.reset()
        #expect(backoff.failures == 0)
    }
}
