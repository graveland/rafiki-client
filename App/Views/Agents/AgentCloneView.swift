import RafikiKit
import SwiftUI

/// Names the copy of an agent and picks its model.
struct AgentCloneView: View {
    @Bindable var form: AgentCloneForm
    let onClose: () -> Void
    @State private var isPickingModel = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    FormTextField("Name", text: $form.name, prompt: "Unnamed")
                    ModelRow(title: form.modelTitle) { isPickingModel = true }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        FormFooter(
                            "A new agent that starts from the last finished turn. \(form.title) goes on as it is."
                        )
                        if form.isClaude {
                            FormFooter(
                                "The copy runs as fundi, which does not use the Claude subscription.")
                        }
                    }
                }
                if let error = form.error {
                    Section { Text(error).foregroundStyle(.red).textSelection(.enabled) }
                }
            }
            .formStyle(.grouped)
            .disabled(form.isWorking)
            .navigationTitle("Clone \(form.title)")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .sheet(isPresented: $isPickingModel) {
                ModelPickerView(form: form) { isPickingModel = false }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onClose)
                        .disabled(form.isWorking)
                        #if os(macOS)
                            .keyboardShortcut(.cancelAction)
                        #endif
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await form.submit() }
                    } label: {
                        if form.isWorking {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Clone")
                        }
                    }
                    .disabled(!form.canSubmit)
                }
            }
            .task { await form.load() }
            .onChange(of: form.cloneID) { _, id in if id != nil { onClose() } }
        }
        #if os(macOS)
            .frame(width: 500, height: 300)
        #endif
        .interactiveDismissDisabled(form.isWorking)
    }
}

/// A form row that shows the chosen model and opens the picker.
struct ModelRow: View {
    let title: String
    let onPick: () -> Void

    var body: some View {
        Button(action: onPick) {
            ChoiceLabel(title: "Model", value: title)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model, \(title)")
    }
}

/// A form row whose whole width opens a choice.
struct ChoiceLabel: View {
    let title: String
    let value: String

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Text(value)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
            }
        }
        .contentShape(Rectangle())
    }
}
