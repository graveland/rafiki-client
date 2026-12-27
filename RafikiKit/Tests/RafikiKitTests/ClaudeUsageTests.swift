import Foundation
import RafikiSDK
import SwiftProtobuf
import Testing

@testable import RafikiKit

@Suite @MainActor struct ClaudeUsageTests {
    private let now = Date(timeIntervalSince1970: 1_798_316_400)

    /// Whether the server has answered once and is asked again.
    private func asked(_ server: StubServer) async -> Bool {
        for _ in 0..<500 where server.requests.count < 2 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return server.requests.count > 1
    }

    private func window(used: Double, left: TimeInterval) -> UsageWindow {
        UsageWindow(
            id: "5h", length: 5 * 3600, used: used, resetAt: now.addingTimeInterval(left), seenAt: now)
    }

    @Test func aFastPaceSaysWhenTheLimitIsReached() throws {
        // 2 h in with 80% used: the other 20% lasts half an hour, and the reset is 3 h away.
        let fast = window(used: 0.8, left: 3 * 3600)
        #expect(try abs(#require(fast.runsOutAt).timeIntervalSince(now) - 1800) < 1)
        #expect(fast.level == .warning)
        let text = try #require(fast.warning(now: now.addingTimeInterval(-1)))
        #expect(text == "At this pace the limit is reached in 30m, 2h 30m before the reset.")
        #expect(fast.warning(now: now.addingTimeInterval(3600))?.contains("reached in") == false)
    }

    @Test func aPaceThatLastsSaysNothing() {
        let slow = window(used: 0.3, left: 3 * 3600)
        #expect(slow.runsOutAt == nil && slow.warning(now: now) == nil && slow.level == .normal)
        #expect(slow.percent == "30%")
        #expect(slow.left(now: now) == "3h 0m")
    }

    @Test func aFastStartIsToldButNotColoured() {
        let early = window(used: 0.3, left: 4.2 * 3600)
        #expect(early.runsOutAt != nil && early.warning(now: now) != nil)
        #expect(early.level == .normal)
        #expect(window(used: 0.55, left: 3 * 3600).level == .warning)
    }

    @Test func aYoungWindowIsNotProjected() {
        #expect(window(used: 0.05, left: 5 * 3600 - 60).runsOutAt == nil)
        #expect(window(used: 0.05, left: 6 * 3600).runsOutAt == nil)
    }

    @Test func aFullWindowIsCritical() {
        let full = window(used: 1, left: 600)
        #expect(full.level == .critical && full.warning(now: now) == "The limit is reached.")
        #expect(window(used: 0.91, left: 60).level == .critical)
    }

    @Test func onlyCurrentAnswersAreDrawn() async throws {
        let seen = now
        let server = try await StubServer { _ in
            try .unary(
                Rafiki_V1_GetRateLimitStatusResponse.with {
                    $0.fiveH.utilization = 0.42
                    $0.fiveH.resetAt = Google_Protobuf_Timestamp(date: seen.addingTimeInterval(600))
                    $0.sevenD.utilization = 0.1
                    $0.updatedAt = Google_Protobuf_Timestamp(date: seen)
                })
        }
        let usage = ClaudeUsage(interval: .milliseconds(20))
        #expect(usage.windows(now: now).isEmpty)
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let task = Task { await usage.follow(client) }
        #expect(await asked(server))
        #expect(usage.windows(now: now).map(\.percent) == ["42%", "10%"])
        // The five hour window has reset since, and the week's says no time.
        #expect(usage.windows(now: now.addingTimeInterval(660)).map(\.id) == ["7d"])
        #expect(usage.windows(now: now.addingTimeInterval(16 * 60)).isEmpty)
        task.cancel()
        await task.value
    }

    @Test func aServerWithNothingToTellDrawsNothing() async throws {
        let server = try await StubServer { _ in try .error(404, code: "not_found") }
        let usage = ClaudeUsage(interval: .milliseconds(20))
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let task = Task { await usage.follow(client) }
        #expect(await asked(server))
        #expect(usage.windows(now: now).isEmpty)
        task.cancel()
        await task.value
    }
}
