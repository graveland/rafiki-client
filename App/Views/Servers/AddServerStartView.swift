import SwiftUI

/// With no server saved, the app opens on Add server.
struct AddServerStartView: View {
    let model: AppModel
    @State private var editor = ServerEditor(mode: .add)

    var body: some View {
        NavigationStack {
            ServerFormView(
                model: model,
                editor: editor,
                onSave: { await model.save(editor) },
                onSaveAnyway: { await model.saveAnyway(editor) },
                onCancel: nil,
                onDone: nil)
        }
        .frame(minWidth: 420, minHeight: 360)
    }
}
