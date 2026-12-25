import RafikiKit
import SwiftUI

/// The agent tree for the active server.
struct AgentListView: View {
    @Bindable var model: AppModel

    var body: some View {
        Group {
            if let session = model.session {
                let serverID = session.server.id
                let collapsed = model.collapsedAgents(for: serverID)
                let rows = session.agents.tree.rows(collapsed: collapsed)
                if rows.isEmpty {
                    ContentUnavailableView {
                        Label("No agents", systemImage: "person.3")
                    } description: {
                        Text("Agents appear here as the server reports them.")
                    }
                } else {
                    List {
                        ForEach(rows) { row in
                            AgentRowView(
                                model: model,
                                row: row,
                                isSelected: model.selectedAgentID == row.agent.id,
                                isCollapsed: collapsed.contains(row.agent.id),
                                onSelect: { model.selectAgent(row.agent.id) },
                                onToggle: {
                                    model.toggleCollapsed(
                                        serverID: serverID, agentID: row.agent.id)
                                }
                            )
                            .listRowSeparator(.hidden)
                        }
                    }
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
}
