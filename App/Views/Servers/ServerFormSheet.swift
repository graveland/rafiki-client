import SwiftUI

/// The add and edit form in its own sheet.
struct ServerFormSheet: View {
    let model: AppModel
    @Bindable var editor: ServerEditor
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            ServerFormView(
                model: model,
                editor: editor,
                onSave: { await model.save(editor) },
                onSaveAnyway: { await model.saveAnyway(editor) },
                onCancel: onDone,
                onDone: onDone)
        }
        .frame(minWidth: 400, minHeight: 320)
    }
}
