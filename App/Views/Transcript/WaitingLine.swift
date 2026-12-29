import RafikiKit
import SwiftUI

/// What the transcript knows about the thing its agent waits for.
struct Waiting {
    let text: String
    var work: [PendingWork] = []
    var agents: [Agent] = []
    /// Opens what the wait is about, for one that needs no list.
    var open: (() -> Void)?
    var openAgent: (String) -> Void = { _ in }

    fileprivate var hasDetails: Bool { !work.isEmpty || !agents.isEmpty }
}

extension Edge {
    /// Opens a popover above a line at the bottom of the window. macOS takes the edge of the line, iOS
    /// the edge of the popover that has the arrow.
    static var aboveLine: Edge {
        #if os(macOS)
            .top
        #else
            .bottom
        #endif
    }
}

/// The line above the message box for a waiting agent. A click shows what it waits for.
struct WaitingLine: View {
    let waiting: Waiting
    /// Goes to the tool call that started the work.
    let onShowCall: (String) -> Void
    @State private var showsDetails = false

    var body: some View {
        if waiting.open != nil || waiting.hasDetails {
            Button {
                if let open = waiting.open { open() } else { showsDetails = true }
            } label: {
                ActivityLine(text: waiting.text, isWaiting: true, opens: true)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showsDetails, arrowEdge: .aboveLine) {
                WaitingDetails(
                    waiting: waiting,
                    onShowCall: { id in
                        showsDetails = false
                        onShowCall(id)
                    },
                    onOpenAgent: { id in
                        showsDetails = false
                        waiting.openAgent(id)
                    }
                )
                .presentationCompactAdaptation(.sheet)
                .presentationDetents([.medium, .large])
            }
        } else {
            ActivityLine(text: waiting.text, isWaiting: true)
        }
    }
}

private struct WaitingDetails: View {
    let waiting: Waiting
    let onShowCall: (String) -> Void
    let onOpenAgent: (String) -> Void

    var body: some View {
        FitToContent(widths: 340...760, maxHeight: maxHeight) { details }
    }

    /// A popover that needs more room than the window has may leave it, but not the screen.
    private var maxHeight: CGFloat {
        #if os(macOS)
            (NSScreen.main?.visibleFrame.height ?? 800) * 0.75
        #else
            .infinity
        #endif
    }

    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(waiting.text).font(.headline)
                ForEach(waiting.work) { work in
                    PendingWorkRow(work: work) { onShowCall(work.callID) }
                }
                ForEach(waiting.agents) { agent in
                    Button {
                        onOpenAgent(agent.id)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: AgentRowText.symbol(for: agent))
                                .foregroundStyle(.secondary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(agent.title)
                                Text(AgentRowText.accessibilityLabel(for: agent))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .imageScale(.small)
                                .foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens the agent")
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// As wide as the longest line of its content and as tall as the content is at that width,
/// within limits. A sheet gives a fixed size, which it fills.
private struct FitToContent: Layout {
    let widths: ClosedRange<CGFloat>
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        #if os(macOS)
            let proposal = ProposedViewSize.unspecified
        #endif
        let longestLine = content.sizeThatFits(.unspecified).width.rounded(.up)
        let width = proposal.width ?? min(max(longestLine, widths.lowerBound), widths.upperBound)
        let height =
            proposal.height
            ?? min(content.sizeThatFits(.init(width: width, height: nil)).height, maxHeight)
        return CGSize(width: width, height: height)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        subviews.first?.place(at: bounds.origin, proposal: .init(bounds.size))
    }
}

private struct PendingWorkRow: View {
    let work: PendingWork
    let onShowCall: () -> Void

    private var isJob: Bool { work.kind == .job }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isJob ? "terminal" : "clock")
                .foregroundStyle(isJob ? .orange : .secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(work.text)
                    .font(isJob ? .callout.monospaced() : .callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    facts
                    Spacer(minLength: 8)
                    Button("Show in transcript", action: onShowCall)
                        .buttonStyle(.borderless)
                        .foregroundStyle(Color.accentColor)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private var facts: some View {
        switch work.kind {
        case .job:
            if let executor = work.executor { Text("\(executor) \u{00B7}") }
            if let startedAt = work.startedAt {
                Text("running for \(Text(startedAt, style: .relative))").monospacedDigit()
            }
        case .wakeup:
            if let firesAt = work.firesAt {
                Text(
                    "wakes \(firesAt.formatted(date: .omitted, time: .shortened)), in \(Text(firesAt, style: .relative))"
                )
                .monospacedDigit()
            }
        case .cron(let expression):
            Text("repeats \(Text(expression).font(.caption.monospaced()))")
        }
    }
}
