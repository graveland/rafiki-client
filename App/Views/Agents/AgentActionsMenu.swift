import RafikiKit
import SwiftUI

/// The actions for one non-native agent, in a context menu and the transcript
/// toolbar.
struct AgentActionsMenu: View {
    let model: AppModel
    let agent: Agent

    /// Whether the agent verbs' keys act on this agent, which is the one the menu
    /// names. A key acts on the open agent, so a row that is not open shows no key:
    /// the glyph would promise a key that changes some other agent.
    private var showsKeys: Bool { model.selectedAgentID == agent.id }

    var body: some View {
        if !agent.isNative {
            Button(model.isPinned(agent) ? "Unpin" : "Pin") {
                model.togglePin(agent)
            }
            #if os(macOS)
                .agentShortcut(showsKeys ? .pin : nil)
            #endif
            Button("Edit") {
                model.requestEdit(agent)
            }
            #if os(macOS)
                .agentShortcut(showsKeys ? .edit : nil)
            #endif
            if agent.kind != "script" {
                Button("Clone") {
                    model.requestClone(agent)
                }
                if !AgentRowText.isExited(agent) {
                    Divider()
                    Button("Compact conversation") {
                        Task { await model.compact(agent) }
                    }
                    Button("Clear conversation") {
                        model.requestClear(agent)
                    }
                }
            }
            Divider()
            if AgentRowText.isExited(agent) {
                Button("Resume") {
                    Task { await model.resume(agent) }
                }
            } else {
                Button("Stop agent") {
                    model.requestStop(agent)
                }
                #if os(macOS)
                    .agentShortcut(showsKeys ? .stop : nil)
                #endif
            }
            Button(agent.isCloseProtected ? "Unprotect from close" : "Protect from close") {
                Task { await model.toggleCloseProtection(agent) }
            }
            #if os(macOS)
                .agentShortcut(showsKeys ? .protect : nil)
            #endif
            Button("Close", role: .destructive) {
                model.requestClose(agent)
            }
            #if os(macOS)
                .agentShortcut(showsKeys ? .close : nil)
            #endif
        }
    }
}
