import RafikiKit
import RafikiSDK
import SwiftUI

nonisolated struct TranscriptBlockRow<Block: TranscriptRowContent>: View, Equatable {
    let block: Block
    let childID: String
    /// Whether the agent still works on this message, so its calls can get results.
    let isAwaited: Bool
    let thinking: ThinkingMemory
    let revealThinking: @MainActor () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.block == rhs.block && lhs.childID == rhs.childID && lhs.isAwaited == rhs.isAwaited
    }

    @MainActor var body: some View {
        TranscriptRow(
            block: block.display, childID: childID, isAwaited: isAwaited, thinking: thinking,
            revealThinking: revealThinking)
    }
}

private struct TranscriptRow: View {
    let block: DisplayBlock
    let childID: String
    let isAwaited: Bool
    let thinking: ThinkingMemory
    let revealThinking: () -> Void

    var body: some View {
        switch block.kind {
        case .user:
            UserBlockRow(block: block)
        case .assistant:
            AssistantBlockRow(
                block: block, childID: childID, isAwaited: isAwaited, thinking: thinking,
                revealThinking: revealThinking)
        case .system:
            SystemBlockRow(block: block, childID: childID)
        }
    }
}

struct UserBlockRow: View {
    let block: DisplayBlock

    var body: some View {
        ChatBubbleChrome(side: .trailing, background: Color.accentColor, foreground: .white) {
            VStack(alignment: .trailing, spacing: 6) {
                ContentImages(images: block.images)
                if !block.text.isEmpty {
                    Text(block.text)
                        .textSelection(.enabled)
                }
            }
        }
        .padding(.horizontal)
    }
}

struct AssistantBlockRow: View {
    let block: DisplayBlock
    let childID: String
    let isAwaited: Bool
    let thinking: ThinkingMemory
    let revealThinking: () -> Void

    private var markdownKey: String {
        TranscriptFormat.cacheKey(childID: childID, blockID: block.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !block.thinking.allSatisfy(\.isWhitespace) {
                ThinkingBox(
                    blockID: block.id, text: block.thinking, memory: thinking,
                    reveal: revealThinking)
            }
            if !block.text.isEmpty || !block.images.isEmpty {
                ChatBubbleChrome(side: .leading, background: agentBubbleBackground) {
                    VStack(alignment: .leading, spacing: 6) {
                        ContentImages(images: block.images)
                        if !block.text.isEmpty {
                            if block.isPartial {
                                ChatStreamingMarkdown(key: markdownKey, source: block.text)
                            } else {
                                ChatMarkdownText(key: markdownKey, source: block.text)
                            }
                        }
                    }
                }
            }
            if !block.toolCalls.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(block.toolCalls) { call in
                        ToolCallRow(call: call, isAwaited: isAwaited)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
    }
}

/// Remembers which thinking boxes are open for as long as the transcript is on
/// screen, so a box keeps its state when its row is unloaded or settles.
@MainActor
final class ThinkingMemory {
    private var open = OpenThinking()
    private var rows: [OpenThinking.Row] = []

    func rowsChanged(_ rows: [OpenThinking.Row]) {
        self.rows = rows
        open.rowsChanged(rows)
    }

    func isOpen(_ id: String) -> Bool { open.contains(id) }

    func toggle(_ id: String) { open.toggle(id, in: rows) }

    static func anchor(_ blockID: String) -> String { "thinking.\(blockID)" }
}

struct ThinkingBox: View {
    let blockID: String
    let text: String
    let memory: ThinkingMemory
    let reveal: () -> Void
    @State private var isOpen: Bool
    @State private var justOpened = false

    init(blockID: String, text: String, memory: ThinkingMemory, reveal: @escaping () -> Void) {
        self.blockID = blockID
        self.text = text
        self.memory = memory
        self.reveal = reveal
        self._isOpen = State(initialValue: memory.isOpen(blockID))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                memory.toggle(blockID)
                isOpen = memory.isOpen(blockID)
                justOpened = isOpen
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                        .accessibilityHidden(true)
                    Image(systemName: "brain")
                        .font(.caption)
                        .foregroundStyle(.purple)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    Text("Thinking")
                        .font(.subheadline)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            if isOpen {
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8)
            }
        }
        .transcriptCard()
        .id(ThinkingMemory.anchor(blockID))
        // The list keeps its bottom in place, so a long thought opens with its start off the top.
        .onGeometryChange(for: CGRect.self) { geometry in
            geometry.frame(in: .named("transcript"))
        } action: { frame in
            guard justOpened else { return }
            justOpened = false
            if frame.minY < 0 { reveal() }
        }
    }
}

struct SystemBlockRow: View {
    let block: DisplayBlock
    let childID: String
    @State private var expanded = false

    private var title: String {
        TranscriptFormat.systemTitle(injectedKind: block.injectedKind, text: block.text)
    }

    private var markdownKey: String {
        TranscriptFormat.cacheKey(childID: childID, blockID: block.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded, !block.text.isEmpty {
                ChatMarkdownText(key: markdownKey, source: block.text)
                    .padding(.bottom, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .transcriptCard()
        .padding(.horizontal)
    }
}

struct ToolCallRow: View {
    let call: DisplayToolCall
    let isAwaited: Bool
    @State private var expanded: Bool

    init(call: DisplayToolCall, isAwaited: Bool, initiallyExpanded: Bool = false) {
        self.call = call
        self.isAwaited = isAwaited
        self._expanded = State(initialValue: initiallyExpanded)
    }

    private var outcome: ToolOutcome {
        ToolOutcome(
            tool: call.name, isRunning: call.isRunning, isQueued: call.isQueued,
            hasEnded: call.hasEnded, isAwaited: isAwaited, isError: call.isError,
            result: call.resultText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    let kind = ToolKind(tool: call.name)
                    let outcome = outcome
                    OutcomeIcon(outcome: outcome)
                        .frame(width: 14)
                    if let symbol = kind.symbol {
                        Image(systemName: symbol)
                            .font(.caption)
                            .foregroundStyle(kind.tint)
                            .frame(width: 18)
                            .accessibilityHidden(true)
                    }
                    Text(ToolKind.title(call.name))
                        .font(.system(.caption, design: .monospaced))
                        .fontWeight(.semibold)
                    let summary = TranscriptFormat.toolSummary(call.inputJSON)
                    if !summary.isEmpty {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    if case .commandFailed(let how) = outcome {
                        Text(how)
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundStyle(.orange)
                            .accessibilityHidden(true)
                    }
                    if let duration = call.duration {
                        Text(TranscriptFormat.durationText(duration))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                details
                    .padding(.bottom, 8)
            }
            if !call.resultImages.isEmpty {
                ContentImages(images: call.resultImages)
                    .padding(.bottom, 8)
            }
        }
        .transcriptCard()
    }

    @ViewBuilder
    private var details: some View {
        if !call.inputJSON.isEmpty {
            ToolDetailBox(
                title: "Input",
                text: TranscriptFormat.prettyJSON(call.inputJSON),
                maxHeight: 200)
        }
        if let result = call.resultText, !result.isEmpty {
            ToolDetailBox(title: "Result", text: result, maxHeight: 400)
        }
    }
}

/// Red is for a call that did not go through; a command that ran and failed is orange.
private struct OutcomeIcon: View {
    let outcome: ToolOutcome

    var body: some View {
        switch outcome {
        case .running:
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel("Running")
        case .queued:
            icon("ellipsis.circle", .secondary, "Queued: it runs after the calls before it")
        case .succeeded:
            icon("checkmark.circle.fill", .green, "Done")
        case .commandFailed(let how):
            icon("exclamationmark.triangle.fill", .orange, "Command failed, \(how)")
        case .background:
            icon("clock.fill", .secondary, "Still running in the background")
        case .callFailed:
            icon("xmark.circle.fill", .red, "The call failed")
        case .unfinished:
            icon("minus.circle", .secondary, "No result")
        }
    }

    private func icon(_ name: String, _ tint: Color, _ label: String) -> some View {
        Image(systemName: name)
            .font(.caption)
            .foregroundStyle(tint)
            .accessibilityLabel(label)
            .help(label)
    }
}

private struct ToolDetailBox: View {
    let title: String
    let text: String
    let maxHeight: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
            ScrollView {
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(maxHeight: maxHeight)
            .background(Color.primary.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
}

#Preview("Long tool result") {
    ScrollView {
        ToolCallRow(
            call: DisplayToolCall(
                id: "call", name: "bash",
                inputJSON: "{\n  \"command\": \"tail -n 200 /var/log/rafiki.log\"\n}",
                resultText: String(
                    repeating: "2026-12-25T12:00:00Z served ListChildren for child_01\n", count: 80),
                resultImages: [], isRunning: false, isError: false, duration: .milliseconds(340)),
            isAwaited: false, initiallyExpanded: true
        )
        .padding()
        .frame(maxWidth: 520, alignment: .leading)
    }
}
