import Foundation

/// An agent that a provider's rate limit stopped and that the daemon resumes by itself.
///
/// The daemon reports it as waiting on `schedule` with the one-line message
/// `rate limited (HTTP 429); auto-resume at <RFC 3339 UTC>`. The time in it is not the
/// operator's, so the app draws its own sentence.
public enum RateLimitPause {
    private static let marker = "auto-resume at "

    /// When the daemon resumes the agent, or nil when it is not paused by a rate limit.
    public static func resumeAt(for agent: Agent) -> Date? {
        guard agent.display == .waiting, agent.waitingOn == "schedule",
            agent.message.hasPrefix("rate limited"),
            let range = agent.message.range(of: marker)
        else { return nil }
        let stamp = agent.message[range.upperBound...].prefix { !$0.isWhitespace }
        return try? Date(String(stamp), strategy: .iso8601)
    }

    /// "Rate limited. Resumes at 14:20", with the day when that is not today.
    public static func summary(
        resumeAt: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        var style = Date.FormatStyle(
            locale: locale, calendar: calendar, timeZone: calendar.timeZone
        ).hour().minute()
        if !calendar.isDate(resumeAt, inSameDayAs: now) {
            style = style.weekday(.abbreviated).month(.abbreviated).day()
        }
        return "Rate limited. Resumes at \(resumeAt.formatted(style))"
    }

    /// The summary and how long is left, rounded up to the minute.
    public static func countdown(
        resumeAt: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current
    ) -> String {
        let left = resumeAt.timeIntervalSince(now)
        guard left > 0 else { return "Rate limited. Resuming now." }
        let minutes = Int((left / 60).rounded(.up))
        let days = minutes / 1440
        let hours = minutes % 1440 / 60
        var parts: [String] = []
        if days > 0 { parts.append("\(days) d") }
        if hours > 0 { parts.append("\(hours) h") }
        if days == 0, minutes % 60 > 0 { parts.append("\(minutes % 60) min") }
        let text = summary(resumeAt: resumeAt, now: now, calendar: calendar, locale: locale)
        return "\(text), in \(parts.joined(separator: " "))."
    }
}
