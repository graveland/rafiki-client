import Foundation

/// How much of its model's context window an agent uses, as of its last call to the model.
public struct ContextUsage: Equatable, Sendable {
    public enum Level: Sendable { case normal, high, critical }

    public let tokens: Int64
    /// 0 when the daemon does not know the model's window.
    public let window: Int64
    /// The agent's own warning level as a fraction of the window, or nil for the adaptive one.
    public let warning: Double?

    public init(tokens: Int64, window: Int64, warning: Double?) {
        self.tokens = tokens
        self.window = window
        self.warning = warning
    }

    /// Nil until the agent has made a call.
    public init?(_ agent: Agent) {
        guard let tokens = agent.contextTokens, tokens > 0 else { return nil }
        self.init(tokens: tokens, window: agent.contextWindow, warning: Double(agent.contextWarning))
    }

    public var fraction: Double? {
        window > 0 ? min(Double(tokens) / Double(window), 1) : nil
    }

    /// Where the daemon warns the agent: `contextWarningThreshold` in rafiki's
    /// cmd/rafikid/context_usage.go, with the defaults of its settings.
    public var warningFraction: Double {
        if let warning { return warning }
        guard window > 0 else { return 0.8 }
        return min(0.8, max(0.5, 400_000 / Double(window)))
    }

    public var level: Level {
        guard let fraction else { return .normal }
        if fraction >= 0.9 { return .critical }
        return fraction >= warningFraction ? .high : .normal
    }

    /// A whole number of percent, or the tokens when there is no window to compare with.
    public var label: String {
        fraction.map { "\(Int(($0 * 100).rounded()))" } ?? Self.short(tokens)
    }

    public var detail: String {
        guard window > 0 else { return "\(Self.short(tokens)) tokens. The size of the window is not known." }
        return "\(Self.short(tokens)) of \(Self.short(window)) tokens"
    }

    public var spoken: String {
        guard window > 0 else { return "Context: \(Self.short(tokens)) tokens" }
        return "Context: \(label) percent used"
    }

    static func short(_ count: Int64) -> String {
        switch count {
        case 1_000_000...:
            let millions = (Double(count) / 100_000).rounded() / 10
            return "\(millions.formatted(.number.precision(.fractionLength(0...1))))M"
        case 1000...: return "\(count / 1000)k"
        default: return "\(count)"
        }
    }
}
