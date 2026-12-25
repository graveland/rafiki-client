import Foundation
import RafikiSDK

/// A transcript block flattened for drawing. It carries the strings and image
/// bytes a row needs, so a preview can build one without the SDK.
struct DisplayBlock: Identifiable, Equatable {
    let id: String
    let kind: TranscriptBlock.Kind
    let text: String
    let thinking: String
    let images: [Data]
    let toolCalls: [DisplayToolCall]
    let injectedKind: String?
    let isPartial: Bool
}

struct DisplayToolCall: Identifiable, Equatable {
    let id: String
    let name: String
    let inputJSON: String
    let resultText: String
    let resultImages: [Data]
    let isRunning: Bool
    let isError: Bool
    let duration: Duration?
}

extension DisplayBlock {
    init(_ block: TranscriptBlock) {
        self.init(
            id: block.id,
            kind: block.kind,
            text: block.text,
            thinking: block.thinking,
            images: TranscriptFormat.imageData(block.content),
            toolCalls: block.toolCalls.map(DisplayToolCall.init),
            injectedKind: block.injectedKind,
            isPartial: block.isPartial)
    }
}

extension DisplayToolCall {
    init(_ call: ToolCall) {
        let content = call.result?.content ?? []
        self.init(
            id: call.id,
            name: call.name,
            inputJSON: call.inputJSON,
            resultText: TranscriptFormat.resultText(content),
            resultImages: TranscriptFormat.imageData(content),
            isRunning: call.isRunning,
            isError: call.isError,
            duration: call.duration)
    }
}

/// The formatting rules the transcript rows share.
enum TranscriptFormat {
    private static let summaryKeys = [
        "command", "file_path", "path", "pattern", "query", "url", "description",
    ]

    /// The first string value among the summary keys, on one line, or empty.
    static func toolSummary(_ inputJSON: String) -> String {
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
    static func prettyJSON(_ raw: String) -> String {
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
    static func resultText(_ content: [Rafiki_V1_ContentBlock]) -> String {
        content.compactMap { block in
            guard case .text(let text)? = block.block else { return nil }
            return text.text
        }.joined(separator: "\n")
    }

    /// The bytes of every image block in the content.
    static func imageData(_ content: [Rafiki_V1_ContentBlock]) -> [Data] {
        content.compactMap { block in
            guard case .image(let image)? = block.block, !image.data.isEmpty else { return nil }
            return image.data
        }
    }

    /// The title of a system block: its injected kind, else the first line.
    static func systemTitle(injectedKind: String?, text: String) -> String {
        if let injectedKind, !injectedKind.isEmpty {
            return injectedKind
        }
        let firstLine =
            text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init) ?? ""
        let title = firstLine.trimmingCharacters(in: .whitespaces)
        return title.isEmpty ? "System" : title
    }

    static func durationText(_ duration: Duration) -> String {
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
}
