import Foundation
import Observation
import RafikiSDK

/// One rolling window of the Claude subscription's limit, as the daemon last saw it.
public struct UsageWindow: Equatable, Sendable, Identifiable {
    public enum Level: Sendable {
        case normal, warning, critical
    }

    /// "5h" or "7d".
    public let id: String
    /// How much is used: 1 is all of it.
    public let used: Double
    public let resetAt: Date?
    /// When, at the pace so far, all of it is used. Nil when that is after the reset, or when
    /// the window is too young to tell.
    public let runsOutAt: Date?

    public init(id: String, length: TimeInterval, used: Double, resetAt: Date?, seenAt: Date) {
        self.id = id
        self.used = used
        self.resetAt = resetAt
        self.runsOutAt = Self.runsOut(length: length, used: used, resetAt: resetAt, seenAt: seenAt)
    }

    private static func runsOut(
        length: TimeInterval, used: Double, resetAt: Date?, seenAt: Date
    ) -> Date? {
        guard let resetAt, used > 0, used < 1 else { return nil }
        let elapsed = length - resetAt.timeIntervalSince(seenAt)
        guard elapsed >= length * 0.05, elapsed < length else { return nil }
        let date = seenAt.addingTimeInterval((1 - used) / (used / elapsed))
        return date < resetAt ? date : nil
    }

    public var level: Level {
        if used >= 0.9 { return .critical }
        // Early in a window one busy hour looks like a pace, so only the details tell it then.
        return used >= 0.7 || (used >= 0.5 && runsOutAt != nil) ? .warning : .normal
    }

    public var percent: String { "\(Int((used * 100).rounded()))%" }

    /// How long until the reset, such as "3h 4m" or "2d 5h".
    public func left(now: Date) -> String? {
        resetAt.map { Self.duration($0.timeIntervalSince(now)) }
    }

    /// The pace in one sentence, or nil when the window lasts until its reset.
    public func warning(now: Date) -> String? {
        if used >= 1 { return "The limit is reached." }
        guard let runsOutAt, let resetAt else { return nil }
        let early = Self.duration(resetAt.timeIntervalSince(runsOutAt))
        guard runsOutAt > now else { return "At this pace the limit is reached \(early) before the reset." }
        let left = Self.duration(runsOutAt.timeIntervalSince(now))
        return "At this pace the limit is reached in \(left), \(early) before the reset."
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(Int(seconds / 60), 0)
        if minutes < 1 { return "less than 1m" }
        if minutes < 60 { return "\(minutes)m" }
        if minutes < 1440 { return "\(minutes / 60)h \(minutes % 60)m" }
        return "\(minutes / 1440)d \(minutes % 1440 / 60)h"
    }
}

/// The signed-in operator's Claude subscription usage on one server.
///
/// The daemon learns it from the answers to agents' own requests, so it moves only while an
/// agent works. An old answer is not shown as current.
@MainActor @Observable
public final class ClaudeUsage {
    public static let staleAfter: TimeInterval = 15 * 60

    private var answer: Rafiki_V1_GetRateLimitStatusResponse?
    /// Whose answer is held, so another server's is never drawn as this one's.
    @ObservationIgnored private var source: ObjectIdentifier?
    @ObservationIgnored private let interval: Duration

    public init(interval: Duration = .seconds(60)) {
        self.interval = interval
    }

    /// Asks now and then once a minute, until the task is cancelled.
    public func follow(_ client: RafikiClient) async {
        if source != ObjectIdentifier(client) {
            source = ObjectIdentifier(client)
            answer = nil
        }
        while !Task.isCancelled {
            do {
                let next = try await ClaudeUsageCalls.status(client)
                if Task.isCancelled { return }
                answer = next
            } catch let error as RafikiError where error.kind == .other(.notFound) {
                answer = nil
            } catch {
                // Kept until it is stale: one lost answer is no reason to blink.
            }
            try? await Task.sleep(for: interval)
        }
    }

    public var updatedAt: Date? {
        answer.flatMap { $0.hasUpdatedAt ? $0.updatedAt.date : nil }
    }

    /// The windows to draw at `now`. Empty when nothing current is known.
    public func windows(now: Date) -> [UsageWindow] {
        guard let answer, let seenAt = updatedAt,
            now.timeIntervalSince(seenAt) <= Self.staleAfter
        else { return [] }
        return [
            Self.window("5h", hours: 5, answer.hasFiveH ? answer.fiveH : nil, seenAt: seenAt, now: now),
            Self.window("7d", hours: 168, answer.hasSevenD ? answer.sevenD : nil, seenAt: seenAt, now: now),
        ].compactMap { $0 }
    }

    /// Nil when nothing is reported, or when the window has reset since.
    private static func window(
        _ id: String, hours: Double, _ window: Rafiki_V1_RateLimitWindow?, seenAt: Date, now: Date
    ) -> UsageWindow? {
        guard let window, window.hasUtilization else { return nil }
        let resetAt = window.hasResetAt ? window.resetAt.date : nil
        if let resetAt, resetAt <= now { return nil }
        return UsageWindow(
            id: id, length: hours * 3600, used: window.utilization, resetAt: resetAt, seenAt: seenAt)
    }
}

private enum ClaudeUsageCalls {
    static func status(_ client: RafikiClient) async throws -> Rafiki_V1_GetRateLimitStatusResponse {
        try await client.call { control in
            await control.getRateLimitStatus(request: .init())
        }
    }
}
