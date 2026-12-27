import RafikiKit
import SwiftUI

/// The actions for one non-native agent, in a context menu and the transcript
/// toolbar.
struct AgentActionsMenu: View {
    let model: AppModel
    let agent: Agent

    var body: some View {
        if !agent.isNative {
            Button(model.isPinned(agent) ? "Unpin" : "Pin") {
                model.togglePin(agent)
            }
            Button("Edit") {
                model.requestEdit(agent)
            }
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
            }
            Button("Close", role: .destructive) {
                model.requestClose(agent)
            }
        }
    }
}
