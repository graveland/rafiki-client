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
