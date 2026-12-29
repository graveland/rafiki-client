import RafikiKit
import SwiftUI

/// What filled an agent's context, as the daemon measured its last request.
struct ContextBreakdownView: View {
    let store: ContextBreakdownStore
    /// What the breakdown needs to change Claude's own tools, for a claude agent.
    var claudeTools: ClaudeToolsContext? = nil
    @State private var claudeListing: ClaudeToolStore?
    @State private var changing: ChangingClaudeTools?

    var body: some View {
        content
            .task {
                guard let claudeTools, claudeListing == nil else { return }
                claudeListing = claudeTools.makeStore()
            }
            .sheet(item: $changing) { change in
                ClaudeToolsView(
                    form: change.form, isExited: claudeTools?.isExited ?? false,
                    opensAt: change.serverName
                ) { changing = nil }
            }
    }

    @ViewBuilder private var content: some View {
        switch store.state {
        case .loading:
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        case .failed(let message):
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .loaded(let breakdown):
            loaded(breakdown)
        }
    }

    private func loaded(_ breakdown: ContextBreakdown) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let warning = breakdown.warning {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle")
                        .accessibilityHidden(true)
                    Text(warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
                .foregroundStyle(.orange)
            }
            if breakdown.freeSpaceText != nil || breakdown.warningLine != nil {
                VStack(alignment: .leading, spacing: 4) {
                    if let free = breakdown.freeSpaceText {
                        Text("Free  \(free)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if let warningLine = breakdown.warningLine {
                        Text(warningLine)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.callout)
            }
            section("Overhead", parts: breakdown.overhead, total: breakdown.overheadTotalText)
            section("Conversation", parts: breakdown.conversation, total: nil)
            if !breakdown.largest.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Largest items").font(.subheadline.weight(.semibold))
                    ForEach(breakdown.largest) { largest in
                        LargestRow(largest: largest)
                    }
                }
            }
            Text("Sizes are estimates, as of the last request.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func section(
        _ title: String, parts: [ContextBreakdown.Part], total: String?
    ) -> some View {
        if !parts.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title).font(.subheadline.weight(.semibold))
                    if let total {
                        Text(total)
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                ForEach(parts) { part in
                    partRow(part)
                }
            }
        }
    }

    @ViewBuilder private func partRow(_ part: ContextBreakdown.Part) -> some View {
        let changeable = part.kind == "tools" && claudeServerNames.contains(part.name)
        if part.items.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                PartRow(part: part)
                if changeable { changeButton(part) }
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(part.items) { item in
                            ItemRow(item: item)
                        }
                    }
                    .padding(.vertical, 4)
                } label: {
                    PartRow(part: part)
                }
                if changeable { changeButton(part) }
            }
        }
    }

    private func changeButton(_ part: ContextBreakdown.Part) -> some View {
        Button("Change\u{2026}") { change(part) }
            .font(.callout)
            .buttonStyle(.borderless)
            .accessibilityLabel("Change \(part.title)")
    }

    private func change(_ part: ContextBreakdown.Part) {
        guard let claudeTools, let form = claudeTools.makeForm() else { return }
        changing = ChangingClaudeTools(form: form, serverName: part.name)
    }

    /// The MCP servers Claude Code has on the agent's machine, once the listing answers.
    private var claudeServerNames: Set<String> {
        guard case .loaded(let listing)? = claudeListing?.state else { return [] }
        return Set(listing.servers.map(\.name))
    }
}

/// What the context breakdown needs to offer a change to Claude's own tools.
struct ClaudeToolsContext {
    /// Whether the agent has exited, so a save needs no restart notice.
    let isExited: Bool
    /// Starts a listing of what Claude Code has on the agent's machine.
    let makeStore: () -> ClaudeToolStore
    /// Makes an edit form for the agent, which holds the checklist's choice and saves it.
    let makeForm: () -> AgentEditForm?
}

private struct ChangingClaudeTools: Identifiable {
    let id = UUID()
    let form: AgentEditForm
    let serverName: String
}

private struct PartRow: View {
    let part: ContextBreakdown.Part

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(part.title)
                Text(part.detail)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text(part.tokensText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ShareBar(share: part.share)
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(part.title), \(part.detail), \(part.tokensText) tokens")
    }
}

private struct ItemRow: View {
    let item: ContextBreakdown.Item

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(item.title)
            Spacer(minLength: 8)
            Text(item.tokensText)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title), \(item.tokensText) tokens")
    }
}

private struct LargestRow: View {
    let largest: ContextBreakdown.Largest

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(largest.ordinalText)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Text(largest.title)
            Spacer(minLength: 8)
            Text(largest.tokensText)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .font(.callout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(largest.ordinalText), \(largest.title), \(largest.tokensText) tokens")
    }
}

private struct ShareBar: View {
    let share: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.2))
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: geometry.size.width * min(max(share, 0), 1))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}
