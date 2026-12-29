import RafikiKit
import SwiftUI

/// The context window of an open agent and what can be done about it.
struct ContextInfo {
    let usage: ContextUsage
    let cost: String?
    let compact: () -> Void
    let clear: () -> Void
    /// Makes a store that starts loading the breakdown for this agent.
    let makeBreakdown: () -> ContextBreakdownStore
    /// What the breakdown needs to change Claude's own tools, for a claude agent.
    var claudeTools: ClaudeToolsContext? = nil
}

extension ContextUsage.Level {
    var tint: Color {
        switch self {
        case .normal: .secondary
        case .high: .orange
        case .critical: .red
        }
    }
}

/// How full the context window is, beside the Send button. A click shows the numbers.
struct ContextRing: View {
    let info: ContextInfo
    @State private var showsDetails = false

    var body: some View {
        Button {
            showsDetails = true
        } label: {
            ContextGauge(usage: info.usage)
                .frame(minWidth: 32, minHeight: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(info.usage.spoken)
        .accessibilityLabel(info.usage.spoken)
        .popover(isPresented: $showsDetails) {
            ContextDetails(info: info) { showsDetails = false }
                .presentationCompactAdaptation(.sheet)
                .presentationDetents([.medium, .large])
        }
    }
}

private struct ContextGauge: View {
    let usage: ContextUsage

    var body: some View {
        let isHigh = usage.level != .normal
        Text(usage.label)
            .font(.caption2.weight(isHigh ? .semibold : .regular))
            .monospacedDigit()
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .foregroundStyle(isHigh ? usage.level.tint : .secondary)
            .padding(4)
            .frame(width: 28, height: 28)
            .background {
                Circle().stroke(.secondary.opacity(0.25), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: usage.fraction ?? 0)
                    .stroke(usage.level.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
    }
}

private struct ContextDetails: View {
    let info: ContextInfo
    let close: () -> Void
    @State private var breakdown: ContextBreakdownStore?
    #if os(iOS)
        @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Context").font(.headline)
                Spacer()
                if info.usage.window > 0 {
                    Text("\(info.usage.label)%").fontWeight(.semibold).monospacedDigit()
                }
            }
            Text(info.usage.detail)
            if info.usage.window > 0, showsClientWarning {
                Text("Rafiki warns the agent at \(Int((info.usage.warningFraction * 100).rounded()))%.")
                    .foregroundStyle(.secondary)
            }
            if let cost = info.cost { Text("\(cost) spent").foregroundStyle(.secondary) }
            Text("As of the last finished turn.").font(.footnote).foregroundStyle(.secondary)
            if let breakdown {
                ScrollView {
                    ContextBreakdownView(store: breakdown, claudeTools: info.claudeTools)
                }
                .frame(maxHeight: 420)
                .scrollBounceBehavior(.basedOnSize)
            }
            HStack {
                Button("Compact") {
                    close()
                    info.compact()
                }
                Button("Clear") {
                    close()
                    info.clear()
                }
            }
            .buttonStyle(.bordered)
        }
        .font(.callout)
        .padding(16)
        .frame(width: isCompact ? nil : 360)
        .frame(maxWidth: isCompact ? .infinity : nil)
        .frame(maxHeight: .infinity, alignment: .top)
        #if os(macOS)
            .fixedSize(horizontal: false, vertical: true)
        #endif
        .onAppear {
            guard breakdown == nil else { return }
            breakdown = info.makeBreakdown()
        }
    }

    /// The daemon's warning line replaces the client's estimate once the breakdown is loaded.
    private var showsClientWarning: Bool {
        guard let breakdown else { return true }
        if case .loaded = breakdown.state { return false }
        return true
    }

    /// A sheet fills the width; a popover is 360 wide.
    private var isCompact: Bool {
        #if os(iOS)
            sizeClass == .compact
        #else
            false
        #endif
    }
}
