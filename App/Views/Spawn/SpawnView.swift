import Observation
import RafikiKit
import SwiftUI

struct SpawnView: View {
    @Bindable var form: SpawnForm
    private let onSpawned: (String) -> Void
    private let onCancel: () -> Void
    @State private var pendingDismiss: PendingDismiss?
    @State private var isPickingModel = false
    @State private var isPickingTools = false
    @FocusState private var nameFocused: Bool

    private enum PendingDismiss: Equatable {
        case cancel
        case done(String)
    }

    init(
        form: SpawnForm,
        onSpawned: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        _form = Bindable(wrappedValue: form)
        self.onSpawned = onSpawned
        self.onCancel = onCancel
    }

    var body: some View {
        NavigationStack {
            Form {
                if let spawned = form.spawned {
                    spawnedContent(spawned)
                } else {
                    formContent
                }
            }
            .formStyle(.grouped)
            #if os(macOS)
                .safeAreaInset(edge: .bottom, spacing: 0) { statusLine }
            #else
                .safeAreaInset(edge: .top, spacing: 0) { statusLine }
            #endif
            .sheet(isPresented: $isPickingModel) {
                ModelPickerView(form: form) { isPickingModel = false }
            }
            .sheet(isPresented: $isPickingTools) {
                ClaudeToolsView(form: form, isExited: false) { isPickingTools = false }
            }
            .sheet(item: $form.newPreset) { preset in
                PresetEditView(
                    form: preset, onSaved: { form.adoptPreset($0) },
                    onClose: { form.newPreset = nil })
            }
            .onAppear { nameFocused = true }
            .background {
                // Return belongs to the prompt while it has the keyboard.
                Button(form.fork == nil ? "Create agent" : "Fork") { Task { await form.submit() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(form.problem != nil)
                    .hidden()
            }
            .navigationTitle(form.fork == nil ? "New agent" : "Fork")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { requestCancel() }
                        .disabled(form.isSpawning || form.isRetryingPrompt)
                        #if os(macOS)
                            .keyboardShortcut(.cancelAction)
                        #endif
                }
                if form.spawned == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            Task { await form.submit() }
                        } label: {
                            if form.isSpawning {
                                ProgressView()
                            } else {
                                Text(form.fork == nil ? "Spawn" : "Fork")
                            }
                        }
                        .disabled(form.problem != nil || form.isSpawning)
                    }
                }
            }
            .task { await form.load() }
            .onChange(of: form.finishedChildID) { _, finished in
                if let finished { onSpawned(finished) }
            }
        }
        #if os(macOS)
            .frame(minWidth: 540, idealWidth: 580, minHeight: 560, idealHeight: 680)
        #endif
        .interactiveDismissDisabled(form.blocksDismissal)
        .alert(
            SpawnDiscardText.title,
            isPresented: Binding(
                get: { pendingDismiss != nil },
                set: { presented in
                    if !presented { pendingDismiss = nil }
                }
            ),
            presenting: pendingDismiss
        ) { action in
            Button("Discard", role: .destructive) {
                pendingDismiss = nil
                perform(action)
            }
            Button("Cancel", role: .cancel) {
                pendingDismiss = nil
            }
        } message: { _ in
            Text(SpawnDiscardText.message)
        }
    }

    /// Above the fields on iOS, where the keyboard covers the end of the form.
    @ViewBuilder private var statusLine: some View {
        if form.spawned == nil, let text = form.error ?? form.problem {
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

    private func requestCancel() {
        guard form.hasUnsentPrompt else {
            onCancel()
            return
        }
        pendingDismiss = .cancel
    }

    private func requestDone(_ childID: String) {
        guard form.hasUnsentPrompt else {
            onSpawned(childID)
            return
        }
        pendingDismiss = .done(childID)
    }

    private func perform(_ action: PendingDismiss) {
        switch action {
        case .cancel:
            onCancel()
        case .done(let childID):
            onSpawned(childID)
        }
    }

    @ViewBuilder private var formContent: some View {
        Group {
            if let fork = form.fork {
                Section {
                    Text(
                        fork.cursor.isEmpty
                            ? "A new agent continues “\(fork.title)” after its last finished turn."
                            : "A new agent continues “\(fork.title)” after the message you chose.")
                } footer: {
                    FormFooter("It runs as fundi, and the old conversation stays as it is.")
                }
            }
            Section {
                TextField("Name", text: $form.name, prompt: Text("Name"))
                    .labelsHidden()
                    .font(.title2.weight(.semibold))
                    .textFieldStyle(.plain)
                    .focused($nameFocused)
                #if os(macOS)
                    LabeledContent("Preset") {
                        presetMenu { Text(form.preset ?? "None") }.fixedSize()
                    }
                #else
                    presetMenu { ChoiceLabel(title: "Preset", value: form.preset ?? "None") }
                        .buttonStyle(.plain)
                #endif
                if form.preset == nil, form.fork == nil {
                    Picker("Kind", selection: $form.kind) {
                        Text("fundi").tag("fundi")
                        Text("claude").tag("claude")
                    }
                    .pickerStyle(.segmented)
                }
            }

            Section {
                HStack {
                    TextField(
                        "Working directory", text: $form.cwd, prompt: Text("Directory on the executor")
                    )
                    .labelsHidden()
                    .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #endif
                    if !form.directorySuggestions.isEmpty {
                        Menu {
                            ForEach(form.directorySuggestions, id: \.self) { directory in
                                Button(directory) { form.cwd = directory }
                            }
                        } label: {
                            Image(systemName: "folder")
                        }
                        .fixedSize()
                        .accessibilityLabel("Suggested directories")
                    }
                }
                Picker("Executor", selection: $form.executorID) {
                    Text("Automatic").tag(String?.none)
                    if let missing = form.missingExecutorID {
                        Text("\(missing) (not available)").tag(String?.some(missing))
                    }
                    ForEach(form.executors, id: \.id) { row in
                        Text(SpawnForm.executorTitle(row))
                            .tag(String?.some(row.id))
                            .selectionDisabled(!row.eligible)
                    }
                }
            } header: {
                Text("Where it works")
            }

            Section {
                TextField(
                    "Prompt", text: $form.prompt,
                    prompt: Text(form.fork == nil ? "What should it do?" : "What should it do next?"),
                    axis: .vertical
                )
                .labelsHidden()
                .lineLimit(4...10)
            } header: {
                Text("Prompt")
            } footer: {
                FormFooter("Sent once the agent is created. Optional.")
            }

            Section {
                ModelRow(title: form.modelTitle) { isPickingModel = true }
                if form.showsClaudeToolsRow {
                    Button {
                        isPickingTools = true
                    } label: {
                        ChoiceLabel(title: "Claude's own tools", value: form.claudeToolsSummary)
                    }
                    .buttonStyle(.plain)
                    .disabled(form.claudeNeedsNewerServer)
                    .accessibilityLabel("Claude's own tools, \(form.claudeToolsSummary)")
                }
                FormTextField("Budget in USD", text: $form.budget, prompt: form.emptyBudgetTitle)
                    #if os(iOS)
                        .keyboardType(.decimalPad)
                    #endif
                if form.canSavePreset {
                    Button("Save as preset", systemImage: "square.stack.3d.up") { form.startPreset() }
                }
            } header: {
                Text("For this agent only")
            } footer: {
                if form.showsClaudeToolsRow {
                    FormFooter("The MCP servers and built-in tools Claude Code loads into every turn.")
                }
            }

            if let loadError = form.loadError {
                Section {
                    Label(loadError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func spawnedContent(
        _ spawned: (childID: String, warnings: [String], promptError: String?)
    ) -> some View {
        Section("Agent created") {
            LabeledContent("Child", value: spawned.childID)
        }
        if !spawned.warnings.isEmpty {
            Section("Warnings") {
                ForEach(Array(spawned.warnings.enumerated()), id: \.offset) { _, warning in
                    Text(warning)
                }
            }
        }
        if let promptError = spawned.promptError {
            Section("Prompt not sent") {
                Text(promptError)
                    .foregroundStyle(.red)
                Button {
                    Task { await form.retryPrompt() }
                } label: {
                    if form.isRetryingPrompt {
                        ProgressView()
                    } else {
                        Text("Retry prompt")
                    }
                }
                .disabled(
                    form.isSpawning || form.isRetryingPrompt
                        || form.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        Section {
            Button {
                requestDone(spawned.childID)
            } label: {
                if form.isSpawning || form.isRetryingPrompt {
                    ProgressView()
                } else {
                    Text("Done")
                }
            }
            .disabled(form.isSpawning || form.isRetryingPrompt)
        }
    }

    /// The operator's own presets, with the worker seats one menu further.
    private func presetMenu(@ViewBuilder label: () -> some View) -> some View {
        let (own, groups) = PresetNames.split(form.presets)
        return Menu {
            Picker("Preset", selection: presetBinding) {
                Text("None").tag("")
                ForEach(own, id: \.name) { Text($0.name).tag($0.name) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if !groups.isEmpty {
                Divider()
                Menu("Worker seats") {
                    ForEach(groups, id: \.name) { group in
                        Menu(group.name) {
                            Picker(group.name, selection: presetBinding) {
                                ForEach(group.rows, id: \.name) { Text($0.name).tag($0.name) }
                            }
                            .pickerStyle(.inline)
                            .labelsHidden()
                        }
                    }
                }
            }
        } label: {
            label()
        }
        .accessibilityLabel("Preset, \(form.preset ?? "None")")
    }

    private var presetBinding: Binding<String> {
        Binding(
            get: { form.preset ?? "" },
            set: { form.preset = $0.isEmpty ? nil : $0 }
        )
    }
}
