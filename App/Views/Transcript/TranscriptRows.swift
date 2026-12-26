import RafikiKit
import RafikiSDK
import SwiftUI

nonisolated struct TranscriptBlockRow<Block: TranscriptRowContent>: View, Equatable {
    let block: Block
    let childID: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.block == rhs.block && lhs.childID == rhs.childID
    }

    @MainActor var body: some View {
        TranscriptRow(block: block.display, childID: childID)
    }
}

private struct TranscriptRow: View {
    let block: DisplayBlock
    let childID: String

    var body: some View {
        switch block.kind {
        case .user:
            UserBlockRow(block: block)
        case .assistant:
            AssistantBlockRow(block: block, childID: childID)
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

    private var markdownKey: String {
        TranscriptFormat.cacheKey(childID: childID, blockID: block.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !block.thinking.isEmpty {
                ThinkingDisclosure(text: block.thinking)
            }
            if !block.text.isEmpty || !block.images.isEmpty {
                ChatBubbleChrome(side: .leading, background: bubbleBackground) {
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
                        ToolCallRow(call: call)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
    }
}

struct ThinkingDisclosure: View {
    let text: String
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
        } label: {
            Text("Thinking")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .transcriptCard()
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
    @State private var expanded: Bool

    init(call: DisplayToolCall, initiallyExpanded: Bool = false) {
        self.call = call
        self._expanded = State(initialValue: initiallyExpanded)
    }

    private var stateText: String {
        if call.isRunning { return "Running" }
        if call.isError { return "Failed" }
        return ""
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
                    stateIcon
                    Text(call.name.isEmpty ? "tool" : call.name)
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
            .accessibilityValue(stateText)
            if expanded {
                details
                    .padding(.bottom, 8)
            }
        }
        .transcriptCard()
    }

    @ViewBuilder
    private var stateIcon: some View {
        if call.isRunning {
            ProgressView()
                .controlSize(.mini)
                .accessibilityLabel("Running")
        } else if call.isError {
            Image(systemName: "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.red)
                .accessibilityLabel("Failed")
        }
    }

    @ViewBuilder
    private var details: some View {
        if !call.inputJSON.isEmpty {
            ToolDetailBox(
                title: "Input",
                text: TranscriptFormat.prettyJSON(call.inputJSON),
                maxHeight: 200)
        }
        if !call.resultText.isEmpty {
            ToolDetailBox(title: "Result", text: call.resultText, maxHeight: 400)
        }
        if !call.resultImages.isEmpty {
            ContentImages(images: call.resultImages)
        }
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
            initiallyExpanded: true
        )
        .padding()
        .frame(maxWidth: 520, alignment: .leading)
    }
}
