import RafikiKit
import SwiftUI

/// Presents the spawn form for the active server. The form object is kept
/// across a new session; its identity is the server, never the session.
struct SpawnSheetHost: View {
    @Bindable var model: AppModel
    let form: SpawnForm

    private var serverKey: String {
        model.servers.activeID?.uuidString ?? "none"
    }

    var body: some View {
        ZStack {
            SpawnView(
                form: form,
                onSpawned: { childID in model.finishSpawn(childID) },
                onCancel: { model.cancelSpawn() }
            )
            .id(serverKey)
            SessionGateOverlay(model: model)
        }
    }
}

/// Shows the spawn form while one is open.
struct SpawnSheet: ViewModifier {
    let model: AppModel

    func body(content: Content) -> some View {
        content.sheet(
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
