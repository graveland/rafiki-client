import RafikiKit
import SwiftUI

/// One row of the agent tree: state, title, model, what it waits on or its
/// message, and its cost, indented by depth.
struct AgentRowView: View {
    let model: AppModel
    let row: AgentRow
    let isSelected: Bool
    let isExpanded: Bool
    /// The digit that opens this pinned agent with Command.
    let shortcut: Int?
    let onSelect: () -> Void
    let onToggle: () -> Void

    private var agent: Agent { row.agent }

    @ViewBuilder var body: some View {
        if agent.isNative {
            rowBody
        } else {
            rowBody
                .contextMenu {
                    AgentActionsMenu(model: model, agent: agent)
                }
        }
    }

    private var rowBody: some View {
        HStack(alignment: .top, spacing: 4) {
            if row.childCount > 0 {
                Button(action: onToggle) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    isExpanded
                        ? "Hide subagents of \(agent.title)"
                        : "Show subagents of \(agent.title)")
            } else {
                Color.clear
                    .frame(width: 28, height: 1)
                    .accessibilityHidden(true)
            }
            let content = AgentRowContent(
                agent: agent, hiddenCount: isExpanded ? 0 : row.childCount, shortcut: shortcut)
            #if os(macOS)
                content
            #else
                Button(action: onSelect) { content }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
            #endif
        }
        .padding(.leading, CGFloat(row.depth) * 14)
        .padding(.vertical, 2)
        #if os(iOS)
            .background(
                isSelected ? Color.accentColor.opacity(0.12) : Color.clear,
                in: RoundedRectangle(cornerRadius: 6)
            )
        #endif
    }
}

private struct AgentRowContent: View {
    let agent: Agent
    /// How many direct subagents the row stands for while it is collapsed.
    let hiddenCount: Int
    let shortcut: Int?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var width: CGFloat = 0

    /// The sidebar's narrowest column leaves less than this for a row's content, where both
    /// context indicators would crowd the title.
    private static let narrowWidth: CGFloat = 240

    private var lineLimit: Int { typeSize.isAccessibilitySize ? 3 : 1 }

    private var stateTint: Color {
        if agent.needsOperator { return .orange }
        switch agent.display {
        case .working:
            return .green
        case .waiting:
            return .orange
        case .failed:
            return .red
        case .idle, .exited:
            return .secondary
        }
    }

    var body: some View {
        let context = AgentRowContext.shown(for: agent, narrow: width < Self.narrowWidth)
        HStack(alignment: .top, spacing: 8) {
            Group {
                if AgentRowText.isWorking(agent) {
                    WorkingSymbol()
                } else {
                    Image(systemName: AgentRowText.symbol(for: agent))
                }
            }
            .foregroundStyle(stateTint)
            .frame(width: 18)
            .accessibilityLabel(AgentRowText.accessibilityLabel(for: agent))
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(agent.title)
                        .font(.body)
                        .fontWeight(agent.needsOperator ? .semibold : .regular)
                        .lineLimit(lineLimit)
                    if agent.isCloseProtected {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Protected from close")
                    }
                    if hiddenCount > 0 {
                        Text("\(hiddenCount)")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.secondary.opacity(0.15), in: Capsule())
                            .accessibilityLabel(
                                hiddenCount == 1 ? "1 subagent" : "\(hiddenCount) subagents")
                    }
                    Spacer(minLength: 4)
                    #if os(macOS)
                        if let shortcut {
                            Text("\u{2318}\(shortcut)")
                                .font(.caption2)
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                                .accessibilityLabel("Command \(shortcut)")
                        }
                    #endif
                    if let warning = context.overheadWarning {
                        Image(systemName: AgentRowContext.overheadSymbol)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .accessibilityLabel(warning)
                            .help(warning)
                    }
                    if let level = context.level, let usage = ContextUsage(agent) {
                        Text("\(usage.label)%")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(level.tint)
                            .monospacedDigit()
                            .accessibilityLabel(usage.spoken)
                            .help(usage.spoken)
                    }
                    if let cost = AgentRowText.costText(agent.costUSD) {
                        Text(cost)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                if !agent.model.isEmpty {
                    Text(agent.model)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(lineLimit)
                }
                let detail = AgentRowText.detail(for: agent)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(agent.needsOperator ? Color.orange : Color.secondary)
                        .fontWeight(agent.needsOperator ? .semibold : .regular)
                        .lineLimit(lineLimit + 1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.width
        } action: { measured in
            width = measured
        }
    }
}
