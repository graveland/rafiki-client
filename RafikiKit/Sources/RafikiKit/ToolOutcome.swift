import Foundation

/// How a tool call ended.
///
/// The daemon marks a call as an error only when the call itself failed: refused arguments, no
/// executor, a denied permission. A command that ran and failed is an ordinary result whose text
/// ends with its exit status, so for the tools that run commands the text is read too.
public enum ToolOutcome: Equatable, Sendable {
    case running
    /// It runs after the calls before it.
    case queued
    case succeeded
    /// The command ran and failed. The label says how, such as "exit 1".
    case commandFailed(String)
    /// The command still runs as a job.
    case background
    /// The call itself failed.
    case callFailed
    /// No result came: the turn ended first.
    case unfinished

    /// `result` is nil while there is none. `isAwaited` says that the agent still works on the
    /// message that made the call: its start is not known when the transcript was opened later, so
    /// one without a result is running then. `hasEnded` tells of a call that ended before its
    /// result came, which is known to have failed or not, and nothing more.
    public init(
        tool: String, isRunning: Bool, isQueued: Bool, hasEnded: Bool, isAwaited: Bool,
        isError: Bool, result: String?
    ) {
        let result = result ?? (isError || hasEnded ? "" : nil)
        guard let result, !isRunning else {
            let isOpen = isRunning || isAwaited
            self = isOpen ? (isQueued ? .queued : .running) : .unfinished
            return
        }
        if ToolKind(tool: tool) == .shell, let read = Self.command(result, isError: isError) {
            self = read
        } else {
            self = isError ? .callFailed : .succeeded
        }
    }

    private static func command(_ result: String, isError: Bool) -> ToolOutcome? {
        let first = withoutExecutor(line(result, last: false))
        // Claude Code's own Bash puts the code first and marks the result as an error.
        if isError {
            return number(first, after: "Exit code ").map { .commandFailed("exit \($0)") }
        }
        if first.hasPrefix("[still running after ") { return .background }
        if first.hasPrefix("Job ") {
            if first.hasSuffix(" is still running.") { return .background }
            if let range = first.range(of: " finished with exit code ") {
                let code = first[range.upperBound...].prefix { $0 != "." }
                return code == "0" ? nil : .commandFailed("exit \(code)")
            }
        }
        let last = withoutExecutor(line(result, last: true))
        if let code = number(last, after: "exit status ") {
            return code == 0 ? nil : .commandFailed("exit \(code)")
        }
        if last.hasPrefix("signal: ") { return .commandFailed(String(last.dropFirst(8))) }
        if last.hasPrefix("[bash: command timed out ") { return .commandFailed("timed out") }
        if last.hasPrefix("[bash: command was canceled") { return .commandFailed("cancelled") }
        return nil
    }

    private static func line(_ text: String, last: Bool) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let end =
            last
            ? trimmed.range(of: "\n", options: .backwards).map { trimmed[$0.upperBound...] }
            : trimmed.range(of: "\n").map { trimmed[..<$0.lowerBound] }
        return String(end ?? trimmed[...]).trimmingCharacters(in: .whitespaces)
    }

    /// An agent with several executors gets each result behind the executor's name: `[greyshift] `.
    private static func withoutExecutor(_ line: String) -> String {
        guard line.hasPrefix("["), let end = line.range(of: "] "),
            !line[..<end.lowerBound].contains(" ")
        else { return line }
        return String(line[end.upperBound...])
    }

    private static func number(_ line: String, after prefix: String) -> Int? {
        line.hasPrefix(prefix) ? Int(line.dropFirst(prefix.count)) : nil
    }
}
