import Foundation
import RafikiSDK

/// Which calls of one message run, which wait for their turn and how long each took.
///
/// Claude Code reports every call of a message as started at once, but it runs its MCP calls,
/// which are most of rafiki's, one after the other. So of those only the first without an end
/// runs, and the time of one begins where the one before it ended.
public struct ToolProgress: Equatable, Sendable {
    public let isQueued: Bool
    public let duration: Duration?

    public static func of(_ calls: [ToolCall]) -> [ToolProgress] {
        var isOneOpen = false
        var lastEnd: Date?
        return calls.map { call in
            guard call.name.hasPrefix("mcp__") else {
                return ToolProgress(
                    isQueued: false,
                    duration: call.duration ?? time(from: call.startedAt, to: call.endedAt))
            }
            let isOpen = call.result == nil && call.endedAt == nil
            defer {
                if isOpen { isOneOpen = true }
                if let end = call.endedAt { lastEnd = end }
            }
            let start = [call.startedAt, lastEnd].compactMap { $0 }.max()
            return ToolProgress(
                isQueued: isOpen && isOneOpen,
                duration: call.duration
                    ?? (call.startedAt == nil ? nil : time(from: start, to: call.endedAt)))
        }
    }

    private static func time(from start: Date?, to end: Date?) -> Duration? {
        guard let start, let end, end >= start else { return nil }
        return .milliseconds(Int((end.timeIntervalSince(start) * 1000).rounded()))
    }
}
