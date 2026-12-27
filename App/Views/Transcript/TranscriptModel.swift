import Foundation
import RafikiKit
import RafikiSDK

/// What the transcript list needs from a row value. A live row wraps the SDK
/// block and converts it only when the row itself is laid out.
protocol TranscriptRowContent: Identifiable, Equatable where ID == String {
    var display: DisplayBlock { get }
    var isPartial: Bool { get }
    var hasRunningTool: Bool { get }
    /// The names of the tools with no result.
    var openTools: [String] { get }
    var toolCallIDs: [String] { get }
    var thinking: String { get }
    var changeKey: String { get }
    var kind: TranscriptBlock.Kind { get }
    var text: String { get }
    var hasImages: Bool { get }
}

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
    /// Nil while there is no result.
    let resultText: String?
    let resultImages: [Data]
    let isRunning: Bool
    let isError: Bool
    let duration: Duration?
}

extension DisplayBlock: TranscriptRowContent {
    var display: DisplayBlock { self }
    var hasImages: Bool { !images.isEmpty }
    var hasRunningTool: Bool { toolCalls.contains(where: \.isRunning) }
    var toolCallIDs: [String] { toolCalls.map(\.id) }
    var openTools: [String] { toolCalls.filter { $0.resultText == nil }.map(\.name) }
    var changeKey: String {
        TranscriptFormat.bottomChangeKey(
            blockID: id, text: text, thinking: thinking, toolCallCount: toolCalls.count)
    }
}

extension TranscriptBlock: TranscriptRowContent {
    var display: DisplayBlock { DisplayBlock(self) }
    var hasImages: Bool { TranscriptFormat.hasImages(content) }
    var hasRunningTool: Bool { toolCalls.contains(where: \.isRunning) }
    var toolCallIDs: [String] { toolCalls.map(\.id) }
    var openTools: [String] { toolCalls.filter { $0.result == nil }.map(\.name) }
    var changeKey: String {
        TranscriptFormat.bottomChangeKey(
            blockID: id, text: text, thinking: thinking, toolCallCount: toolCalls.count)
    }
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
            resultText: call.result.map { _ in TranscriptFormat.resultText(content) },
            resultImages: TranscriptFormat.imageData(content),
            isRunning: call.isRunning,
            isError: call.isError,
            duration: call.duration)
    }
}
