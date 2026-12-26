import Observation
import RafikiKit
import SwiftUI

struct SpawnView: View {
    @Bindable var form: SpawnForm
    private let onSpawned: (String) -> Void
    private let onCancel: () -> Void
    @State private var pendingDismiss: PendingDismiss?
    @State private var isPickingModel = false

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
            .navigationTitle("New agent")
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
                                Text("Spawn")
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
            Section {
                HStack {
                    TextField("Working directory", text: $form.cwd, prompt: Text("/path/on/the/executor"))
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
            } header: {
                Text("Working directory")
            } footer: {
                FormFooter("A path on the executor, not on this device.")
            }

            Section {
                TextField(
                    "Prompt", text: $form.prompt, prompt: Text("What should it do?"), axis: .vertical
                )
                .labelsHidden()
                .lineLimit(4...10)
            } header: {
                Text("Prompt")
            } footer: {
                FormFooter("Sent once the agent is created. Optional.")
            }

            Section("Agent") {
                Picker("Preset", selection: presetBinding) {
                    Text("None").tag("")
                    ForEach(form.presets, id: \.name) { row in
                        Text(row.name).tag(row.name)
                    }
                }
                if form.preset == nil {
                    Picker("Kind", selection: $form.kind) {
                        Text("fundi").tag("fundi")
                        Text("claude").tag("claude")
                    }
                    .pickerStyle(.segmented)
                } else {
                    LabeledContent("Kind", value: form.effectiveKind)
                }
                Button {
                    isPickingModel = true
                } label: {
                    LabeledContent("Model") {
                        HStack(spacing: 6) {
                            Text(form.modelTitle)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "chevron.up.chevron.down")
                                .imageScale(.small)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Model, \(form.modelTitle)")
                Picker("Executor", selection: $form.executorID) {
                    Text("Automatic").tag(String?.none)
                    ForEach(form.executors, id: \.id) { row in
                        Text(SpawnForm.executorTitle(row))
                            .tag(String?.some(row.id))
                            .selectionDisabled(!row.eligible)
                    }
                }
            }

            Section {
                FormTextField("Name", text: $form.name, prompt: "Optional")
                FormTextField("Budget in USD", text: $form.budget, prompt: "No limit")
                    #if os(iOS)
                        .keyboardType(.decimalPad)
                    #endif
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

    private var presetBinding: Binding<String> {
        Binding(
            get: { form.preset ?? "" },
            set: { form.preset = $0.isEmpty ? nil : $0 }
        )
    }
}
