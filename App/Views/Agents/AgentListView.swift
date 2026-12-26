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
                let rows = session.agents.tree.rows(expanded: expanded)
                if rows.isEmpty {
                    ContentUnavailableView {
                        Label("No agents", systemImage: "person.3")
                    } description: {
                        Text("Agents appear here as the server reports them.")
                    }
                } else {
                    list(rows, serverID: serverID, expanded: expanded)
                        .listStyle(.plain)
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

    private func row(_ row: AgentRow, serverID: UUID, expanded: Set<String>) -> some View {
        AgentRowView(
            model: model,
            row: row,
            isSelected: model.selectedAgentID == row.id,
            isExpanded: expanded.contains(row.id),
            onSelect: { model.selectAgent(row.id) },
            onToggle: {
                model.setExpanded(!expanded.contains(row.id), serverID: serverID, agentID: row.id)
            }
        )
        .listRowSeparator(.hidden)
    }

    #if os(macOS)
        /// A selectable list, for the arrow keys.
        private func list(_ rows: [AgentRow], serverID: UUID, expanded: Set<String>) -> some View {
            List(
                selection: Binding(
                    get: { model.selectedAgentID },
                    set: { id in
                        if let id, id != model.selectedAgentID { model.selectAgent(id) }
                    }
                )
            ) {
                ForEach(rows) { item in
                    row(item, serverID: serverID, expanded: expanded).tag(item.id)
                }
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
        private func list(_ rows: [AgentRow], serverID: UUID, expanded: Set<String>) -> some View {
            List {
                ForEach(rows) { item in
                    row(item, serverID: serverID, expanded: expanded)
                }
            }
        }
    #endif
}
