#if os(macOS)
    import RafikiKit
    import RafikiSDK
    import SwiftUI

    /// The secrets that agents can be given. Values are typed here and never shown again.
    struct SecretsView: View {
        @State private var library: SecretLibrary
        @State private var editing: SecretForm?
        @State private var deleting: String?

        init(client: RafikiClient) {
            _library = State(initialValue: SecretLibrary(client: client))
        }

        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("Agents use a secret by its name and never see its value.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    if library.isBusy { ProgressView().controlSize(.small) }
                    Button("Import from Vault") { Task { await library.importFromVault() } }
                        .disabled(library.isBusy)
                    Button("New secret", systemImage: "plus") { editing = library.form() }
                }
                .padding()
                if let error = library.error {
                    message(error).foregroundStyle(.red)
                } else if let imported = library.imported {
                    message(imported).foregroundStyle(.secondary)
                }
                Divider()
                List {
                    ForEach(library.rows, id: \.name) { row($0) }
                }
                .listStyle(.inset)
                .overlay {
                    if !library.isLoaded {
                        if library.error == nil { ProgressView() }
                    } else if library.rows.isEmpty {
                        ContentUnavailableView("No secrets", systemImage: "key")
                    }
                }
            }
            .task { await library.load() }
            .sheet(item: $editing) { form in
                SecretEditView(form: form) {
                    editing = nil
                    // Also after a failure: the definition can be saved without all its values.
                    Task { await library.load() }
                }
            }
            .alert(
                "Delete \(deleting ?? "")?",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                presenting: deleting
            ) { name in
                Button("Delete", role: .destructive) { Task { await library.delete(name) } }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text(
                    "Agents can no longer use it. Values stored in rafiki are deleted and cannot be restored."
                )
            }
        }

        private func message(_ text: String) -> some View {
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .bottom])
        }

        private func row(_ row: Rafiki_V1_SecretDefinition) -> some View {
            HStack(spacing: 12) {
                Button {
                    editing = library.form(row)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.name).fontWeight(.medium)
                        if !row.description_p.isEmpty {
                            Text(row.description_p).font(.callout).lineLimit(2)
                        }
                        Text(facts(row)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                let missing =
                    row.source == "vault" ? [] : row.fields.map(\.key).filter { !row.hasValue_p.contains($0) }
                if !missing.isEmpty {
                    Label(
                        "No value for \(missing.joined(separator: ", "))",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.caption)
                    .foregroundStyle(.orange)
                }
                Button("Delete", systemImage: "trash") { deleting = row.name }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            .padding(.vertical, 4)
        }

        private func facts(_ row: Rafiki_V1_SecretDefinition) -> String {
            let variables = row.allFields ? ["every field"] : row.fields.map(\.env)
            let place = row.source == "vault" ? "Vault, \(row.path)" : "rafiki"
            return "\(variables.joined(separator: ", ")) \u{00B7} \(place)"
        }
    }

    private struct SecretEditView: View {
        @Bindable var form: SecretForm
        let onClose: () -> Void

        var body: some View {
            VStack(spacing: 0) {
                Form {
                    Section {
                        if form.isNew {
                            TextField("Name", text: $form.name, prompt: Text("github"))
                        } else {
                            LabeledContent("Name", value: form.name)
                        }
                        TextField("Description", text: $form.about, prompt: Text("What it gives access to"))
                        Picker("Stored in", selection: $form.isVault) {
                            Text("rafiki").tag(false)
                            Text("Vault").tag(true)
                        }
                        .disabled(!form.isNew)
                        if form.isVault {
                            TextField("Path", text: $form.path, prompt: Text("kv/data/shared/github"))
                            Toggle("Every field of this path", isOn: $form.takesAllFields)
                        }
                    } footer: {
                        Text("Agents read the name and the description, so put nothing secret in them.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !(form.isVault && form.takesAllFields) {
                        ForEach($form.fields) { $field in fieldSection($field) }
                        Section { Button("Add field", systemImage: "plus") { form.addField() } }
                    }
                }
                .formStyle(.grouped)
                .autocorrectionDisabled()
                Divider()
                HStack(spacing: 12) {
                    if let error = form.error {
                        Text(error).foregroundStyle(.red).textSelection(.enabled)
                    } else if let problem = form.problem {
                        Text(problem).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if form.isSaving { ProgressView().controlSize(.small) }
                    Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
                    Button("Save") { Task { if await form.save() { onClose() } } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(form.problem != nil || form.isSaving)
                }
                .font(.callout)
                .padding()
            }
            .frame(width: 520, height: 560)
            .interactiveDismissDisabled()
        }

        private func fieldSection(_ field: Binding<SecretForm.Field>) -> some View {
            Section {
                TextField("Field", text: field.key, prompt: Text("token"))
                TextField("Environment variable", text: field.env, prompt: Text("GH_TOKEN"))
                if !form.isVault {
                    SecureField(
                        "Value", text: field.value,
                        prompt: Text(field.wrappedValue.hasValue ? "Stored. Type to replace it" : "Not set"))
                }
                Toggle("Hide the value in what agents see", isOn: field.isHidden)
                if form.fields.count > 1 {
                    Button("Remove field", role: .destructive) {
                        form.fields.removeAll { $0.id == field.wrappedValue.id }
                    }
                }
            }
        }
    }
#endif
