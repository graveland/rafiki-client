#if os(macOS)
    import RafikiKit
    import SwiftUI

    /// The first macOS column: the saved servers and the Questions entry with
    /// its count.
    struct ServerSidebarView: View {
        @Bindable var model: AppModel
        @Binding var selection: MacShellView.SidebarSelection?
        @State private var editor: ServerEditor?

        var body: some View {
            List(selection: $selection) {
                Section("Servers") {
                    ForEach(model.servers.servers) { server in
                        ServerRowView(
                            server: server, isActive: server.id == model.servers.activeID
                        )
                        .tag(MacShellView.SidebarSelection.server(server.id))
                        .contextMenu {
                            ServerActionsMenuContent(
                                server: server,
                                onEdit: { editor = model.makeEditor(for: server) },
                                onSignOut: { model.requestSignOut(server) },
                                onRemove: { model.requestRemove(server) })
                        }
                    }
                }
                Section {
                    QuestionsSidebarRow(count: model.openQuestionCount)
                        .tag(MacShellView.SidebarSelection.questions)
                }
            }
            .listStyle(.sidebar)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        editor = model.makeEditor(for: nil)
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add server")
                }
            }
            .sheet(item: $editor) { editor in
                ServerFormSheet(
                    model: model, editor: editor,
                    onDone: { self.editor = nil })
            }
        }
    }

    /// The Questions entry in the first column, with the count awaiting an answer.
    struct QuestionsSidebarRow: View {
        let count: Int

        var body: some View {
            HStack(spacing: 6) {
                Label("Questions", systemImage: "questionmark.bubble")
                Spacer(minLength: 4)
                Text("\(count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Questions")
            .accessibilityValue("\(count) awaiting answer")
        }
    }
#endif
