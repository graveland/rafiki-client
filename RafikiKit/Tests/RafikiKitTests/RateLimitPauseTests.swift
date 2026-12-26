import Foundation
import Testing

@testable import RafikiKit

@Suite struct RateLimitPauseTests {
    private let resume = Date(timeIntervalSince1970: 1_798_316_400)  // 2026-12-26T20:20:00Z

    private var edmonton: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: -6 * 3600)!
        return calendar
    }

    private func agent(
        _ message: String, display: Agent.Display = .waiting, waitingOn: String = "schedule"
    ) -> Agent {
        Agent(
            id: "c_a", name: "a", model: "m", kind: "claude", cwd: "/", parentID: nil,
            isNative: false, status: "idle", display: display, waitingOn: waitingOn,
            message: message, costUSD: nil)
    }

    private let message = "rate limited (HTTP 429); auto-resume at 2026-12-26T20:20:00Z"

    @Test func theTimeComesFromTheDaemonsMessage() {
        #expect(RateLimitPause.resumeAt(for: agent(message)) == resume)
    }

    @Test func otherWaitsAreNotRateLimits() {
        #expect(RateLimitPause.resumeAt(for: agent("")) == nil)
        #expect(RateLimitPause.resumeAt(for: agent("rate limited (HTTP 429); auto-resume at soon")) == nil)
        #expect(RateLimitPause.resumeAt(for: agent(message, waitingOn: "question")) == nil)
        #expect(RateLimitPause.resumeAt(for: agent(message, display: .working)) == nil)
    }

    @Test func theCountdownIsInTheOperatorsZone() {
        func text(_ before: TimeInterval) -> String {
            RateLimitPause.countdown(
                resumeAt: resume, now: resume.addingTimeInterval(-before), calendar: edmonton,
                locale: Locale(identifier: "en_GB"))
        }
        #expect(text(90) == "Rate limited. Resumes at 14:20, in 2 min.")
        #expect(text(3600) == "Rate limited. Resumes at 14:20, in 1 h.")
        #expect(text(5400) == "Rate limited. Resumes at 14:20, in 1 h 30 min.")
        #expect(text(0) == "Rate limited. Resuming now.")
        #expect(text(3 * 86400 + 3600).contains("26 Dec"))
        #expect(text(3 * 86400 + 3600).hasSuffix("in 3 d 1 h."))
        #expect(text(86400).hasSuffix("in 1 d."))
    }

    @Test func theAgentRowShowsTheTime() {
        let detail = AgentRowText.detail(for: agent(message))
        #expect(detail.hasPrefix("Rate limited. Resumes at "))
        #expect(!detail.contains("2026-12-26T"))
        #expect(AgentRowText.accessibilityLabel(for: agent(message)) == "Rate limited")
        #expect(AgentRowText.detail(for: agent("")) == "Waiting on schedule")
    }
}
