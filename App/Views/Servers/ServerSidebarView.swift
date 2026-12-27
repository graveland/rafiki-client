#if os(macOS)
    import RafikiKit
    import SwiftUI

    /// The first macOS column: each saved server with its agents and questions.
    struct ServerSidebarView: View {
        @Bindable var model: AppModel
        /// macOS keeps the toolbar buttons of a hidden column.
        let isShown: Bool
        @State private var editor: ServerEditor?

        var body: some View {
            List(selection: $model.sidebar) {
                ForEach(model.servers.servers) { server in
                    let isActive = server.id == model.servers.activeID
                    Section {
                        Label("Agents", systemImage: "person.3")
                            .tag(AppModel.SidebarItem.agents(server.id))
                            .contextMenu { actions(for: server) }
                        QuestionsSidebarRow(count: model.questionCount(for: server.id))
                            .tag(AppModel.SidebarItem.questions(server.id))
                            .contextMenu { actions(for: server) }
                    } header: {
                        ServerRowView(server: server, isActive: isActive)
                            .contextMenu { actions(for: server) }
                    }
                }
            }
            .listStyle(.sidebar)
            .toolbar {
                if isShown {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            editor = model.makeEditor(for: nil)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Add server")
                    }
                }
            }
            .sheet(item: $editor) { editor in
                ServerFormSheet(
                    model: model, editor: editor,
                    onDone: { self.editor = nil })
            }
        }

        private func actions(for server: ServerProfile) -> some View {
            ServerActionsMenuContent(
                server: server,
                onEdit: { editor = model.makeEditor(for: server) },
                onSignOut: { model.requestSignOut(server) },
                onRemove: { model.requestRemove(server) })
        }
    }

    /// A server's Questions entry, with the count awaiting an answer. The count is nil when the
    /// server could not be asked.
    struct QuestionsSidebarRow: View {
        let count: Int?

        var body: some View {
            HStack(spacing: 6) {
                Label("Questions", systemImage: "questionmark.bubble")
                Spacer(minLength: 4)
                if let count, count > 0 {
                    Text("\(count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Questions")
            .accessibilityValue(count.map { "\($0) awaiting answer" } ?? "")
        }
    }
#endif
