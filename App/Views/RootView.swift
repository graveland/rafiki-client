import RafikiKit
import SwiftUI

struct RootView: View {
    @Bindable var model: AppModel
    #if os(macOS)
        @Environment(\.openWindow) private var openWindow
    #elseif os(iOS)
        @Environment(\.scenePhase) private var scenePhase
    #endif

    var body: some View {
        content
            .task { model.start() }
            .sheet(item: $model.agentEdit) { form in
                AgentEditView(form: form, isExited: model.isExited(form.id)) {
                    model.finishEdit()
                }
            }
            .sheet(item: $model.agentClone) { form in
                AgentCloneView(form: form) { model.finishClone() }
            }
            .alert(
                model.dialog?.title ?? "",
                isPresented: Binding(
                    get: { model.dialog != nil },
                    set: { presented in
                        if !presented { model.dialog = nil }
                    }
                ),
                presenting: model.dialog
            ) { dialog in
                dialogActions(dialog)
            } message: { dialog in
                let message = dialog.message
                if !message.isEmpty {
                    Text(message)
                }
            }
            #if os(macOS)
                .onAppear {
                    model.installWindowOpeners(
                        main: { openWindow(id: "main") },
                        library: { openWindow(id: LibraryView.windowID) })
                }
                .background(
                    MainWindowReader { window in
                        model.attachMainWindow(window)
                    }
                )
            #elseif os(iOS)
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .background:
                        model.suspendActive()
                    case .active:
                        model.resumeActive()
                        model.refreshPush()
                    default:
                        break
                    }
                }
            #endif
    }

    @ViewBuilder private var content: some View {
        if model.servers.servers.isEmpty {
            AddServerStartView(model: model)
        } else {
            #if os(macOS)
                MacShellView(model: model)
            #else
                IOSShellView(model: model)
            #endif
        }
    }

    @ViewBuilder private func dialogActions(_ dialog: AppDialog) -> some View {
        switch dialog {
        case .message:
            Button("OK", role: .cancel) {}
        case .confirmClear(let agent):
            Button("Clear", role: .destructive) {
                Task { await model.clear(agent) }
            }
            Button("Cancel", role: .cancel) {}
        case .confirmStop(let agent, let count):
            if count > 0 {
                Button(AgentActionText.stopWithSubagents(agent, subagentCount: count)) {
                    Task { await model.stop(agent, includingDescendants: true) }
                }
            }
            Button(AgentActionText.stopOnly(agent)) {
                Task { await model.stop(agent, includingDescendants: false) }
            }
            Button("Cancel", role: .cancel) {}
        case .confirmClose(let agent, let count):
            if count > 0 {
                Button(AgentActionText.closeWithSubagents(agent, subagentCount: count)) {
                    Task { await model.close(agent, includingDescendants: true) }
                }
            }
            Button(AgentActionText.closeOnly(agent)) {
                Task { await model.close(agent, includingDescendants: false) }
            }
            Button("Cancel", role: .cancel) {}
        case .confirmCloseExited(let count, _):
            Button(AgentActionText.closeExitedButton(count), role: .destructive) {
                Task { await model.closeAllExited() }
            }
            Button("Cancel", role: .cancel) {}
        case .confirmSignOut(let server):
            Button("Sign out", role: .destructive) {
                Task {
                    if let failure = await model.signOut(server.id) {
                        model.showMessage(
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
                        model.showMessage(
                            title: "Could not remove \(server.displayName)",
                            message: failure)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
