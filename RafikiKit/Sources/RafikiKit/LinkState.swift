import Connect
import RafikiSDK

/// Where a store's connection to the daemon stands.
public enum LinkState: Equatable, Sendable {
    case stopped
    /// Reading the first snapshot. What is held may be out of date.
    case connecting
    case live
    case reconnecting(attempt: Int)
    /// Retrying cannot help.
    case failed(RafikiError)
}

extension RafikiError {
    /// Worth trying again after a wait. A deadline counts: a daemon that has
    /// just restarted holds calls until its executors are back, which can take
    /// longer than one call is allowed.
    public var isRetryable: Bool {
        kind == .unavailable || kind == .idle || kind == .other(.deadlineExceeded)
    }
}
