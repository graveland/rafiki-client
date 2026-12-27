import RafikiKit
import SwiftUI

/// The agent tree for the active server.
struct AgentListView: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if let session = model.session {
                let serverID = session.server.id
                let expanded = model.expandedAgents(for: serverID)
                let (pinned, rest) = model.agentRows(session)
                if pinned.isEmpty, rest.isEmpty {
                    ContentUnavailableView {
                        Label("No agents", systemImage: "person.3")
                    } description: {
                        Text(
                            model.hidesExited
                                ? "Exited agents are hidden."
                                : "Agents appear here as the server reports them.")
                    } actions: {
                        if model.hidesExited {
                            Button("Show exited agents") { model.hidesExited = false }
                        }
                    }
                } else {
                    list(pinned, rest, serverID: serverID, expanded: expanded)
                        .listStyle(.plain)
                        .task(id: pinned.map(\.id)) {
                            for row in pinned { await session.agents.loadContext(row.id) }
                        }
                }
            } else {
                ContentUnavailableView {
                    Label("No agents", systemImage: "person.3")
                } description: {
                    Text(
                        model.isOpeningSession
                            ? "Loading agents."
                            : "Agents appear here once a server is open.")
                }
            }
        }
        .navigationTitle("Agents")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.presentSpawn()
                } label: {
                    Label("New agent", systemImage: "plus")
                }
                .disabled(!model.canSpawn)
                #if os(iOS)
                    .keyboardShortcut("n", modifiers: .command)
                #endif
            }
        }
        .sheet(
            isPresented: Binding(
                get: { model.openSpawn != nil },
                set: { presented in
                    if !presented { model.cancelSpawn() }
                }
            )
        ) {
            if let open = model.openSpawn {
                SpawnSheetHost(model: model, form: open.form)
            }
        }
    }

    /// The pinned agents, which a drag puts in order, and the others below them.
    @ViewBuilder private func rows(
        _ pinned: [AgentRow], _ rest: [AgentRow], serverID: UUID, expanded: Set<String>
    ) -> some View {
        if !pinned.isEmpty {
            let order = pinned.filter { $0.depth == 0 }.map(\.id)
            Section("Pinned") {
                ForEach(pinned) { item in
                    row(
                        item, serverID: serverID, expanded: expanded,
                        shortcut: order.firstIndex(of: item.id).map { $0 + 1 }
                    )
                    .tag(item.id)
                    .moveDisabled(item.depth > 0)
                }
                .onMove { source, destination in
                    guard let from = source.first else { return }
                    model.pins.move(row: from, to: destination, rows: pinned, server: serverID)
                }
            }
        }
        if !rest.isEmpty {
            if pinned.isEmpty {
                others(rest, serverID: serverID, expanded: expanded)
            } else {
                Section("Others") { others(rest, serverID: serverID, expanded: expanded) }
            }
        }
    }

    private func others(
        _ rows: [AgentRow], serverID: UUID, expanded: Set<String>
    ) -> some View {
        ForEach(rows) { item in
            row(item, serverID: serverID, expanded: expanded, shortcut: nil).tag(item.id)
        }
    }

    private func row(
        _ row: AgentRow, serverID: UUID, expanded: Set<String>, shortcut: Int?
    ) -> some View {
        AgentRowView(
            model: model,
            row: row,
            isSelected: model.selectedAgentID == row.id,
            isExpanded: expanded.contains(row.id),
            shortcut: shortcut.flatMap { $0 <= PinnedAgents.shortcutCount ? $0 : nil },
            onSelect: { model.selectAgent(row.id) },
            onToggle: {
                model.setExpanded(!expanded.contains(row.id), serverID: serverID, agentID: row.id)
            }
        )
        .listRowSeparator(.hidden)
    }

    #if os(macOS)
        /// A selectable list, for the arrow keys.
        private func list(
            _ pinned: [AgentRow], _ rest: [AgentRow], serverID: UUID, expanded: Set<String>
        ) -> some View {
            let rows = pinned + rest
            return List(
                selection: Binding(
                    get: { model.selectedAgentID },
                    set: { id in
                        if let id, id != model.selectedAgentID { model.selectAgent(id) }
                    }
                )
            ) {
                self.rows(pinned, rest, serverID: serverID, expanded: expanded)
            }
            .onKeyPress(.rightArrow) {
                guard let item = rows.first(where: { $0.id == model.selectedAgentID }),
                    item.childCount > 0, !expanded.contains(item.id)
                else { return .ignored }
                model.setExpanded(true, serverID: serverID, agentID: item.id)
                return .handled
            }
            .onKeyPress(.leftArrow) {
                guard let item = rows.first(where: { $0.id == model.selectedAgentID }) else {
                    return .ignored
                }
                if item.childCount > 0, expanded.contains(item.id) {
                    model.setExpanded(false, serverID: serverID, agentID: item.id)
                    return .handled
                }
                guard item.depth > 0, let parent = item.agent.parentID else { return .ignored }
                model.selectAgent(parent)
                return .handled
            }
        }
    #else
        private func list(
            _ pinned: [AgentRow], _ rest: [AgentRow], serverID: UUID, expanded: Set<String>
        ) -> some View {
            List {
                rows(pinned, rest, serverID: serverID, expanded: expanded)
            }
        }
    #endif
}
