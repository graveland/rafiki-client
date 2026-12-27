import Foundation
import RafikiSDK

/// The formatting and visibility rules the transcript rows share.
public enum TranscriptFormat {
    private static let summaryKeys = [
        "command", "pattern", "query", "file_path", "path", "url", "description",
    ]

    /// The first string value among the summary keys, on one line, or empty.
    public static func toolSummary(_ inputJSON: String) -> String {
        guard let data = inputJSON.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return ""
        }
        for key in summaryKeys {
            guard let value = object[key] as? String else { continue }
            let line = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !line.isEmpty {
                return line
            }
        }
        return ""
    }

    /// The input indented as JSON, or unchanged when it does not parse.
    public static func prettyJSON(_ raw: String) -> String {
        guard let data = raw.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data),
            let pretty = try? JSONSerialization.data(
                withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .fragmentsAllowed]),
            let text = String(data: pretty, encoding: .utf8)
        else {
            return raw
        }
        return text
    }

    /// The text of a tool result or message content, one block per line.
    public static func resultText(_ content: [Rafiki_V1_ContentBlock]) -> String {
        content.compactMap { block in
            guard case .text(let text)? = block.block else { return nil }
            return text.text
        }.joined(separator: "\n")
    }

    /// The bytes of every image block in the content.
    public static func imageData(_ content: [Rafiki_V1_ContentBlock]) -> [Data] {
        content.compactMap { block in
            guard case .image(let image)? = block.block, !image.data.isEmpty else { return nil }
            return image.data
        }
    }

    public static func hasImages(_ content: [Rafiki_V1_ContentBlock]) -> Bool {
        content.contains { block in
            if case .image? = block.block { return true }
            return false
        }
    }

    /// Whether a block gets a row. The daemon puts the time in front of the messages that wake an
    /// agent, as a block of its own. It is for the model and says nothing to a reader.
    public static func isShown(injectedKind: String?) -> Bool {
        injectedKind != "clock"
    }

    /// The title of a system block: its injected kind, else the first line.
    public static func systemTitle(injectedKind: String?, text: String) -> String {
        if let injectedKind, !injectedKind.isEmpty {
            return injectedKind
        }
        let firstLine =
            text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? ""
        let title = firstLine.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? "System" : title
    }

    public static func durationText(_ duration: Duration) -> String {
        let components = duration.components
        let millis = Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
        if millis < 1000 {
            return "\(Int(millis.rounded()))ms"
        }
        if components.seconds < 60 {
            let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
            return String(format: "%.1fs", seconds)
        }
        let minutes = components.seconds / 60
        let seconds = components.seconds % 60
        return "\(minutes)m \(seconds)s"
    }

    /// Whether the Stop control shows, from the flags the transcript row draws.
    public static func showsStop(
        isReadOnly: Bool, isWorking: Bool, lastBlockIsPartial: Bool, anyToolRunning: Bool
    ) -> Bool {
        guard !isReadOnly else { return false }
        return isWorking || lastBlockIsPartial || anyToolRunning
    }

    /// What a working agent does right now, in a few words. `openTools` are the tools of its last
    /// message that have not ended, and `queued` of them wait for their turn; `text` and `thinking`
    /// are of the message being streamed.
    public static func activity(
        isCompacting: Bool, openTools: [String], queued: Int = 0, text: String, thinking: String
    ) -> String {
        if isCompacting { return "Compacting the conversation" }
        if let tool = openTools.first {
            let running = openTools.count - queued
            let text = running > 1 ? "Running \(running) tools" : "Running \(ToolKind.title(tool))"
            return queued > 0 ? "\(text), \(queued) queued" : text
        }
        if !text.isEmpty { return "Writing" }
        return thinking.isEmpty ? "Working" : "Thinking"
    }

    /// The markdown cache key for a block. The child is part of it because
    /// every streaming block has the same id.
    public static func cacheKey(childID: String, blockID: String) -> String {
        "\(childID)/\(blockID)"
    }

    /// What changes when the last block grows or is replaced. The block count
    /// is not part of it: loading an older page must not look like a new message.
    public static func bottomChangeKey(
        blockID: String, text: String, thinking: String, toolCallCount: Int
    ) -> String {
        "\(blockID):\(text.utf8.count):\(thinking.utf8.count):\(toolCallCount)"
    }
}

/// How long a streaming row has to wait between parses: at most ten a second.
public struct PartialParseThrottle: Sendable, Equatable {
    public static let interval: Duration = .milliseconds(100)

    private var lastParse: ContinuousClock.Instant?

    public init() {}

    public mutating func parsed(at instant: ContinuousClock.Instant) {
        lastParse = instant
    }

    /// How long to wait from `now` until a parse is allowed; nil when one is due.
    public func wait(from now: ContinuousClock.Instant) -> Duration? {
        guard let lastParse else { return nil }
        let elapsed = now - lastParse
        guard elapsed < Self.interval else { return nil }
        return Self.interval - elapsed
    }
}
