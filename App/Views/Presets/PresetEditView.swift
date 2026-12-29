import RafikiKit
import RafikiSDK
import SwiftUI

/// The editor of one preset, with every field the daemon keeps.
struct PresetEditView: View {
    @Bindable var form: PresetForm
    let onSaved: (Rafiki_V1_PresetRow) -> Void
    let onClose: () -> Void
    @State private var isPickingModel = false
    @State private var isPickingTools = false
    @State private var isAskingToDiscard = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        NavigationStack {
            Form { fields }
                .formStyle(.grouped)
                .disabled(form.isSaving)
                .safeAreaInset(edge: .bottom, spacing: 0) { status }
                .sheet(isPresented: $isPickingModel) {
                    ModelPickerView(form: form) { isPickingModel = false }
                }
                .sheet(isPresented: $isPickingTools) {
                    ClaudeToolsView(form: form, isExited: false) { isPickingTools = false }
                }
                .navigationTitle(form.title)
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            if form.hasChanges { isAskingToDiscard = true } else { onClose() }
                        }
                        .disabled(form.isSaving)
                        #if os(macOS)
                            .keyboardShortcut(.cancelAction)
                        #endif
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            Task { await form.save() }
                        } label: {
                            if form.isSaving { ProgressView().controlSize(.small) } else { Text("Save") }
                        }
                        .disabled(
                            form.isSaving || form.problem != nil || !(form.isNew || form.hasChanges))
                    }
                }
                .task { await form.load() }
                .onAppear { nameFocused = form.isNew }
                .onChange(of: form.saved) { _, saved in if let saved { onSaved(saved) } }
                .alert("Discard changes?", isPresented: $isAskingToDiscard) {
                    Button("Discard", role: .destructive, action: onClose)
                    Button("Keep editing", role: .cancel) {}
                }
        }
        #if os(macOS)
            .frame(width: 580, height: 680)
        #endif
        .interactiveDismissDisabled(form.isSaving || form.hasChanges)
    }

    @ViewBuilder private var status: some View {
        if let text = form.error ?? form.problem {
            Text(text)
                .font(.footnote)
                .foregroundStyle(form.error == nil ? Color.secondary : Color.red)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal)
                .padding(.vertical, 8)
                .background(.bar)
        }
    }

    @ViewBuilder private var fields: some View {
        Section {
            if form.isNew {
                FormTextField("Name", text: $form.draft.name, prompt: "Required")
                    .plainTyping()
                    .focused($nameFocused)
            } else {
                LabeledContent("Name", value: form.draft.name)
            }
            FormTextField("Description", text: $form.draft.description_p, prompt: "Optional")
        } footer: {
            if form.isSeat {
                FormFooter(
                    "A name with a colon is a worker seat: agents pick it by this name for the work "
                        + "they hand out. Changes apply to the next agent, not to running ones.")
            } else {
                FormFooter("Changes apply to the next agent, not to running ones.")
            }
        }

        Section {
            Picker(
                "Kind",
                selection: Binding(
                    get: { form.kind }, set: { kind in Task { await form.setKind(kind) } })
            ) {
                ForEach(["fundi", "claude", "script"], id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.segmented)
            if form.hasModel {
                ModelRow(title: form.modelTitle) { isPickingModel = true }
            }
            if form.isFundi {
                Picker("Thinking", selection: $form.draft.thinking) {
                    Text("Default").tag("")
                    ForEach(["off", "low", "medium", "high", "xhigh"], id: \.self) { Text($0).tag($0) }
                }
            }
            if form.kind == "claude" {
                Picker("File and shell tools", selection: $form.draft.workspaceTools) {
                    Text("Default").tag("")
                    Text("Rafiki's, on the executor").tag("rafiki")
                    Text("Claude Code's own").tag("native")
                }
                Button {
                    isPickingTools = true
                } label: {
                    ChoiceLabel(title: "Claude's own tools", value: form.claudeToolsSummary)
                }
                .buttonStyle(.plain)
                .disabled(form.claudeNeedsNewerServer)
                .accessibilityLabel("Claude's own tools, \(form.claudeToolsSummary)")
                FormTextField("List tools in", text: $form.cwd, prompt: "The working directory")
                    .plainTyping()
            }
            if form.hasModel {
                FormTextField("Provider", text: $form.draft.provider, prompt: "From the model")
                    .plainTyping()
            }
        } footer: {
            if form.kind == "claude" {
                FormFooter(
                    "Default gives an agent you create the documentation server, and a worker none.")
            }
        }

        Section {
            PromptField(
                title: "Extra instructions", text: $form.draft.appendSystemPrompt,
                prompt: "Added after the agent's own instructions")
            if form.isFundi {
                PromptField(
                    title: "System prompt", text: $form.draft.systemPrompt,
                    prompt: "Replaces the default when it is not empty")
                Picker("Project instruction files", selection: $form.contextFiles) {
                    Text("Default").tag(PresetForm.ContextFiles.unset)
                    Text("Read them").tag(PresetForm.ContextFiles.on)
                    Text("Skip them").tag(PresetForm.ContextFiles.off)
                }
            }
        } header: {
            Text("Instructions")
        }

        Section {
            FormTextField("Budget in USD", text: $form.budget, prompt: "Not set")
            FormTextField("Subagents at once", text: $form.maxChildren, prompt: "Default")
            FormTextField("Levels of subagents", text: $form.maxDepth, prompt: "Default")
        } header: {
            Text("Limits")
        } footer: {
            FormFooter("The budget covers the agent and everything it spawns. 0 is no limit.")
        }

        PresetListSection(
            title: "Secrets", list: $form.secrets, known: form.secretNames, unset: "Not set",
            detail: "Names or patterns such as aws-*, or all. Not set gives an agent you create none.")
        if form.isFundi {
            PresetListSection(
                title: "Tools", list: $form.tools, known: form.toolNames, unset: "All", detail: nil)
            PresetListSection(
                title: "Skills", list: $form.skills, known: form.skillNames, unset: "All",
                detail: nil)
        }
        if form.hasModel {
            PresetListSection(
                title: "MCP servers", list: $form.mcpServers, known: form.serverNames, unset: "All",
                detail: nil)
        }

        if !form.keyProviders.isEmpty {
            Section("Provider keys") {
                ForEach(form.keyProviders, id: \.self) { provider in
                    let current = form.key(for: provider)
                    let names = form.keyNames[provider] ?? []
                    Picker(
                        provider,
                        selection: Binding(
                            get: { current }, set: { form.setKey($0, for: provider) })
                    ) {
                        Text("Default").tag("")
                        ForEach(names, id: \.self) { Text($0).tag($0) }
                        if !current.isEmpty, !names.contains(current) {
                            Text("\(current) (missing)").tag(current)
                        }
                    }
                }
            }
        }

        Section {
            FormTextField("Executor rule", text: $form.draft.executor, prompt: "Any executor")
                .plainTyping()
        } header: {
            Text("Placement")
        } footer: {
            FormFooter(
                "Labels an executor must have, such as os=linux. Used only when the new agent form "
                    + "says Automatic.")
        }

        Section("Labels") {
            ForEach($form.labels) { $label in
                HStack {
                    TextField("Label", text: $label.key, prompt: Text("name")).plainTyping()
                    TextField("Value", text: $label.value, prompt: Text("value")).plainTyping()
                    RemoveButton(what: "label") { form.removeLabel(label.id) }
                }
                .labelsHidden()
            }
            Button("Add label", systemImage: "plus") { form.addLabel() }
        }

        Section {
            ForEach($form.pins) { $pin in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Picker("Pin", selection: $pin.isMemory) {
                            Text("Text").tag(false)
                            Text("Memory").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                        Spacer()
                        RemoveButton(what: "pin") { form.removePin(pin.id) }
                    }
                    TextField(
                        "Pinned text", text: $pin.content,
                        prompt: Text(pin.isMemory ? "projects.rafiki.rules" : "What to keep in view"),
                        axis: .vertical)
                    TextField("Reason", text: $pin.why, prompt: Text("Why it matters"))
                }
                .labelsHidden()
            }
            Button("Add pin", systemImage: "plus") { form.addPin() }
        } header: {
            Text("Pins")
        } footer: {
            FormFooter("Notes that stay in the agent's instructions when its context is compacted.")
        }

        if let loadError = form.loadError {
            Section {
                Label(loadError, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
        }
    }
}

/// A list of names that a preset may leave open.
private struct PresetListSection: View {
    let title: String
    @Binding var list: PresetList
    let known: [String]
    let unset: String
    let detail: String?
    @State private var typed = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        Section {
            Picker(title, selection: $list.mode) {
                Text(unset).tag(PresetList.Mode.unset)
                Text("None").tag(PresetList.Mode.none)
                Text("Only these").tag(PresetList.Mode.only)
            }
            if list.mode == .only {
                ForEach(list.names, id: \.self) { name in
                    HStack {
                        Text(name).font(.callout.monospaced())
                        Spacer()
                        RemoveButton(what: name) { list.toggle(name) }
                    }
                }
                HStack {
                    TextField("Add \(title)", text: $typed, prompt: Text("Type a name"))
                        .labelsHidden()
                        .plainTyping()
                        .focused($isTyping)
                        .onSubmit(addTyped)
                        .onChange(of: isTyping) { _, typing in if !typing { addTyped() } }
                    let left = known.filter { !list.names.contains($0) }
                    if !left.isEmpty {
                        Menu("Add") {
                            ForEach(left, id: \.self) { name in
                                Button(name) { list.toggle(name) }
                            }
                        }
                        .fixedSize()
                    }
                }
            }
        } footer: {
            if let detail { FormFooter(detail) }
        }
    }

    private func addTyped() {
        list.add(typed)
        typed = ""
    }
}

/// A prompt of any length, with its name above it.
private struct PromptField: View {
    let title: String
    @Binding var text: String
    let prompt: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            TextField(title, text: $text, prompt: Text(prompt), axis: .vertical)
                .labelsHidden()
                .lineLimit(3...12)
        }
    }
}

private struct RemoveButton: View {
    let what: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Remove \(what)")
    }
}

extension View {
    /// For names and rules, which nothing may correct or capitalise.
    fileprivate func plainTyping() -> some View {
        autocorrectionDisabled()
            #if os(iOS)
                .textInputAutocapitalization(.never)
            #endif
    }
}
