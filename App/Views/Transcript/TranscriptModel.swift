import Foundation
import RafikiKit
import RafikiSDK

/// What the transcript list needs from a row value. A live row wraps the SDK
/// block and converts it only when the row itself is laid out.
protocol TranscriptRowContent: Identifiable, Equatable where ID == String {
    var display: DisplayBlock { get }
    var isPartial: Bool { get }
    var hasRunningTool: Bool { get }
    /// The names of the tools that have not ended.
    var openTools: [String] { get }
    /// How many of them wait for their turn.
    var queuedTools: Int { get }
    var toolCallIDs: [String] { get }
    var thinking: String { get }
    var changeKey: String { get }
    var kind: TranscriptBlock.Kind { get }
    var text: String { get }
    var hasImages: Bool { get }
    /// Whether a new agent can continue from after this row.
    var canFork: Bool { get }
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
    var isQueued = false
    /// Whether it ended, which can be before its result comes.
    var hasEnded = false
    let duration: Duration?

    var isOpen: Bool { resultText == nil && !hasEnded }
}

extension DisplayBlock: TranscriptRowContent {
    var display: DisplayBlock { self }
    var hasImages: Bool { !images.isEmpty }
    var canFork: Bool { false }
    var hasRunningTool: Bool { toolCalls.contains(where: \.isRunning) }
    var toolCallIDs: [String] { toolCalls.map(\.id) }
    var openTools: [String] { toolCalls.filter(\.isOpen).map(\.name) }
    var queuedTools: Int { toolCalls.count(where: \.isQueued) }
    var changeKey: String {
        TranscriptFormat.bottomChangeKey(
            blockID: id, text: text, thinking: thinking, toolCallCount: toolCalls.count)
    }
}

extension TranscriptBlock: TranscriptRowContent {
    var display: DisplayBlock { DisplayBlock(self) }
    var hasImages: Bool { TranscriptFormat.hasImages(content) }
    var canFork: Bool { ConversationReader.canFork(at: self) }
    var hasRunningTool: Bool { toolCalls.contains(where: \.isRunning) }
    var toolCallIDs: [String] { toolCalls.map(\.id) }
    var openTools: [String] {
        toolCalls.filter { $0.result == nil && $0.endedAt == nil }.map(\.name)
    }
    var queuedTools: Int { ToolProgress.of(toolCalls).count(where: \.isQueued) }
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
            toolCalls: zip(block.toolCalls, ToolProgress.of(block.toolCalls)).map {
                DisplayToolCall($0, progress: $1)
            },
            injectedKind: block.injectedKind,
            isPartial: block.isPartial)
    }
}

extension DisplayToolCall {
    init(_ call: ToolCall, progress: ToolProgress) {
        let content = call.result?.content ?? []
        self.init(
            id: call.id,
            name: call.name,
            inputJSON: call.inputJSON,
            resultText: call.result.map { _ in TranscriptFormat.resultText(content) },
            resultImages: TranscriptFormat.imageData(content),
            isRunning: call.isRunning,
            isError: call.isError,
            isQueued: progress.isQueued,
            hasEnded: call.endedAt != nil,
            duration: progress.duration)
    }
}
