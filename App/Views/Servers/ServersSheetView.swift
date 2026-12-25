#if os(iOS)
    import RafikiKit
    import SwiftUI

    /// The saved servers on iOS, opened from the toolbar menu.
    struct ServersSheetView: View {
        @Bindable var model: AppModel
        @Environment(\.dismiss) private var dismiss
        @State private var editor: ServerEditor?
        @State private var alert: SheetAlert?

        private enum SheetAlert {
            case confirmSignOut(ServerProfile)
            case confirmRemove(ServerProfile)
            case message(title: String, message: String)

            var title: String {
                switch self {
                case .confirmSignOut(let server):
                    return ServerActionText.signOutTitle(server)
                case .confirmRemove(let server):
                    return ServerActionText.removeTitle(server)
                case .message(let title, _):
                    return title
                }
            }

            var message: String {
                switch self {
                case .confirmSignOut(let server):
                    return ServerActionText.signOutMessage(server)
                case .confirmRemove(let server):
                    return ServerActionText.removeMessage(server)
                case .message(_, let message):
                    return message
                }
            }
        }

        var body: some View {
            NavigationStack {
                List {
                    ForEach(model.servers.servers) { server in
                        Button {
                            model.activate(server.id)
                        } label: {
                            ServerRowView(
                                server: server, isActive: server.id == model.servers.activeID)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            ServerActionsMenuContent(
                                server: server,
                                onEdit: { editor = model.makeEditor(for: server) },
                                onSignOut: { alert = .confirmSignOut(server) },
                                onRemove: { alert = .confirmRemove(server) })
                        }
                        .swipeActions(edge: .trailing) {
                            Button("Remove", role: .destructive) {
                                alert = .confirmRemove(server)
                            }
                            Button("Edit") {
                                editor = model.makeEditor(for: server)
                            }
                        }
                    }
                }
                .navigationTitle("Servers")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { dismiss() }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            editor = model.makeEditor(for: nil)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Add server")
                    }
                }
                .alert(
                    alert?.title ?? "",
                    isPresented: Binding(
                        get: { alert != nil },
                        set: { presented in
                            if !presented { alert = nil }
                        }
                    ),
                    presenting: alert
                ) { alert in
                    alertActions(alert)
                } message: { alert in
                    Text(alert.message)
                }
                .sheet(item: $editor) { editor in
                    ServerFormSheet(
                        model: model, editor: editor,
                        onDone: { self.editor = nil })
                }
            }
        }

        @ViewBuilder private func alertActions(_ alert: SheetAlert) -> some View {
            switch alert {
            case .confirmSignOut(let server):
                Button("Sign out", role: .destructive) {
                    Task {
                        if let failure = await model.signOut(server.id) {
                            self.alert = .message(
                                title: "Could not sign out of \(server.displayName)",
                                message: failure)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            case .confirmRemove(let server):
                Button("Remove", role: .destructive) {
                    Task {
                        if let failure = await model.remove(server.id) {
                            self.alert = .message(
                                title: "Could not remove \(server.displayName)",
                                message: failure)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            case .message:
                Button("OK", role: .cancel) {}
            }
        }
    }
#endif
