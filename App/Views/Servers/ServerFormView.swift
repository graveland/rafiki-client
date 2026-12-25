import RafikiKit
import SwiftUI

/// The add and edit server form. Both use the same fields and the same check.
struct ServerFormView: View {
    @Bindable var editor: ServerEditor
    let onSave: () async -> Bool
    let onSaveAnyway: () async -> Bool
    let onCancel: (() -> Void)?
    let onDone: (() -> Void)?

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $editor.name)
                    .disabled(editor.isSaving)
                TextField("Address", text: $editor.address)
                    .disabled(editor.isSaving)
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    #endif
                SecureField("Token", text: $editor.token)
                    .disabled(editor.isSaving)
                if editor.hasStoredToken, editor.token.isEmpty {
                    Text(
                        "Leave the token empty to keep the saved one. A new scheme, host or port discards it."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            } header: {
                Text("Server")
            }

            if let problem = editor.problem {
                Section {
                    Text(problem)
                        .foregroundStyle(.red)
                }
            }

            if editor.canSaveAnyway {
                Section {
                    Button {
                        Task {
                            if await onSaveAnyway() {
                                onDone?()
                            }
                        }
                    } label: {
                        if editor.isSaving {
                            ProgressView()
                        } else {
                            Text("Save anyway")
                        }
                    }
                    .disabled(editor.isSaving)
                } footer: {
                    Text("The server could not be reached to check the address and token.")
                }
            }
        }
        .navigationTitle(editor.title)
        .toolbar {
            if let onCancel {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                        .disabled(editor.isSaving)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task {
                        if await onSave() {
                            onDone?()
                        }
                    }
                } label: {
                    if editor.isSaving {
                        ProgressView()
                    } else {
                        Text("Save")
                    }
                }
                .disabled(editor.isSaving)
            }
        }
        .onChange(of: editor.name) { _, _ in editor.clearCheck() }
        .onChange(of: editor.address) { _, _ in editor.clearCheck() }
        .onChange(of: editor.token) { _, _ in editor.clearCheck() }
    }
}
