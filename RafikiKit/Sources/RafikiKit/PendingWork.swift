import Foundation
import RafikiSDK

/// Something a waiting agent waits for, found in its transcript.
///
/// The daemon says only that an agent waits for a job or a schedule. The transcript has the rest:
/// the call that started it, whose result names it, and what ended it. Work that started before
/// the loaded part of the transcript is not found.
public struct PendingWork: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case job, wakeup
        /// Repeats on this cron expression.
        case cron(String)
    }

    /// The daemon's name for it.
    public let id: String
    public let kind: Kind
    /// The command of a job, or the prompt that a schedule sends.
    public let text: String
    /// The machine a job runs on, when the agent has more than one.
    public let executor: String?
    public let startedAt: Date?
    /// When a schedule fires. For one that repeats this is the first time, so it can be over.
    public let firesAt: Date?
    /// The tool call that started it.
    public let callID: String

    /// When the daemon kills a job that still runs, for a job that has a limit.
    let endsBy: Date?

    /// The jobs that still run at `now`, oldest first.
    ///
    /// A job past its limit has ended even when no notice of it is in the transcript.
    public static func jobs(in events: [Rafiki_V1_Event], now: Date) -> [PendingWork] {
        find(in: events).filter { $0.kind == .job && ($0.endsBy.map { $0 > now } ?? true) }
    }

    /// The schedules that still fire after `now`, in the order they were made.
    public static func schedules(in events: [Rafiki_V1_Event], now: Date) -> [PendingWork] {
        find(in: events).filter { work in
            switch work.kind {
            case .job: false
            case .wakeup: work.firesAt.map { $0 > now } ?? true
            case .cron: true
            }
        }
    }

    // MARK: - Reading the transcript

    private struct Call {
        let name: String
        let input: [String: Any]
        let date: Date?
    }

    private static func find(in events: [Rafiki_V1_Event]) -> [PendingWork] {
        var calls: [String: Call] = [:]
        var open: [PendingWork] = []
        for event in events {
            switch event.payload {
            case .assistantMessage(let message)?:
                for case .toolUse(let use)? in message.content.map(\.block) {
                    let name = ToolKind.bareName(use.name)
                    guard names.contains(name) else { continue }
                    let input = try? JSONSerialization.jsonObject(with: Data(use.inputJson.utf8))
                    calls[use.id] = Call(
                        name: name, input: input as? [String: Any] ?? [:],
                        date: event.hasTs ? event.ts.date : nil)
                }
            case .userMessage(let message)?:
                for block in message.injected where block.injectedKind == "jobs" {
                    open.removeAll { block.text.text.contains("background job \($0.id) (") }
                }
                for case .toolResult(let result)? in message.content.map(\.block) {
                    guard let call = calls[result.toolUseID], !result.isError else { continue }
                    apply(
                        TranscriptFormat.resultText(result.content), of: call, id: result.toolUseID,
                        to: &open)
                }
            default: break
            }
        }
        return open
    }

    private static let names: Set<String> = [
        "bash", "bash_start", "bash_output", "bash_kill", "schedulewakeup", "croncreate",
        "crondelete",
    ]

    private static func apply(
        _ result: String, of call: Call, id: String, to open: inout [PendingWork]
    ) {
        func string(_ key: String) -> String { call.input[key] as? String ?? "" }
        func start(
            _ name: String, _ kind: Kind, _ text: String, firesAt: Date? = nil, limit: TimeInterval? = nil
        ) {
            open.append(
                PendingWork(
                    id: name, kind: kind, text: text,
                    executor: string("executor").isEmpty ? nil : string("executor"),
                    startedAt: call.date, firesAt: firesAt, callID: id,
                    endsBy: limit.flatMap { call.date?.addingTimeInterval($0) }))
        }
        switch call.name {
        case "bash", "bash_start":
            // Only the first line is the daemon's; the rest is what the command printed.
            let first = String(result.prefix { $0 != "\n" })
            for mark in ["moved to the background as job ", "tarted background job "] {
                if let handle = word(after: mark, in: first) {
                    start(
                        handle, .job, string("command"),
                        limit: duration(after: "killed if still running after ", in: first))
                    break
                }
            }
        case "bash_output":
            let handle = string("handle")
            let first = result.prefix { $0 != "\n" }
            if first.contains("Job \(handle) finished") || first.contains("no such job") {
                open.removeAll { $0.id == handle }
            }
        case "bash_kill":
            open.removeAll { $0.id == string("handle") }
        case "schedulewakeup":
            // An agent has one wakeup: a new one takes the place of the last.
            open.removeAll { $0.kind == .wakeup }
            if let name = word(after: "wakeup ", in: result), result.contains(" scheduled for ") {
                start(name, .wakeup, string("prompt"), firesAt: date(after: "scheduled for ", in: result))
            }
        case "croncreate":
            if let name = word(after: "scheduled ", in: result) {
                let fires = date(after: "next fire ", in: result)
                let repeats = !result.hasSuffix("one-shot")
                start(name, repeats ? .cron(string("cron")) : .wakeup, string("prompt"), firesAt: fires)
            }
        case "crondelete":
            open.removeAll { $0.id == string("id") }
        default: break
        }
    }

    private static func word(after mark: String, in text: String) -> String? {
        guard let range = text.range(of: mark) else { return nil }
        let word = text[range.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        return word.isEmpty ? nil : String(word)
    }

    /// A duration as Go prints it, such as `1h0m0s`.
    private static func duration(after mark: String, in text: String) -> TimeInterval? {
        guard let range = text.range(of: mark) else { return nil }
        var total = 0.0
        var digits = ""
        for character in text[range.upperBound...] {
            if character.isNumber || character == "." {
                digits.append(character)
                continue
            }
            guard let value = Double(digits),
                let unit = ["h": 3600.0, "m": 60, "s": 1][String(character)]
            else { break }
            total += value * unit
            digits = ""
        }
        return total > 0 ? total : nil
    }

    private static func date(after mark: String, in text: String) -> Date? {
        guard let range = text.range(of: mark) else { return nil }
        let stamp = text[range.upperBound...].prefix { !$0.isWhitespace && $0 != "," }
        return try? Date(String(stamp), strategy: .iso8601)
    }
}
