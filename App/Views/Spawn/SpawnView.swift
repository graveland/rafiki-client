import Observation
import RafikiKit
import SwiftUI

struct SpawnView: View {
    @Bindable var form: SpawnForm
    private let onSpawned: (String) -> Void
    private let onCancel: () -> Void
    @State private var pendingDismiss: PendingDismiss?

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
            .safeAreaInset(edge: .top, spacing: 0) { statusLine }
            .navigationTitle("New agent")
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

    /// Above the fields, because the keyboard covers the end of the form.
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

    private var formContent: some View {
        Group {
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
                } else {
                    LabeledContent("Kind", value: form.effectiveKind)
                }
                TextField("Name", text: $form.name)
                Picker("Model", selection: $form.model) {
                    Text("Default").tag("")
                    ForEach(form.models, id: \.id) { row in
                        Text(row.name.isEmpty ? row.id : row.name).tag(row.id)
                    }
                    if !form.model.isEmpty,
                        !form.models.contains(where: { $0.id == form.model })
                    {
                        Text(form.model).tag(form.model)
                    }
                }
                LabeledContent("Executor") {
                    Menu {
                        Button("Automatic") { form.executorID = nil }
                        ForEach(form.executors, id: \.id) { row in
                            Button(SpawnForm.executorTitle(row)) {
                                form.executorID = row.id
                            }
                            .disabled(!row.eligible)
                        }
                    } label: {
                        Text(selectedExecutorTitle)
                    }
                }
            }

            Section {
                HStack {
                    TextField("Working directory on the executor", text: $form.cwd)
                    if !form.directorySuggestions.isEmpty {
                        Menu {
                            ForEach(form.directorySuggestions, id: \.self) { directory in
                                Button(directory) { form.cwd = directory }
                            }
                        } label: {
                            Image(systemName: "folder")
                        }
                        .accessibilityLabel("Suggested directories")
                    }
                }
            } header: {
                Text("Working directory")
            } footer: {
                Text("A path on the executor, not on this device. It must start with /.")
            }

            Section {
                TextField("Max cost", text: $form.budget)
                    #if os(iOS)
                        .keyboardType(.decimalPad)
                    #endif
            } header: {
                Text("Budget")
            } footer: {
                Text("Leave it empty for no limit. 0 is refused. Parsed in your locale's format.")
            }

            Section {
                TextField("Prompt", text: $form.prompt, axis: .vertical)
                    .lineLimit(3...8)
            } header: {
                Text("Prompt")
            } footer: {
                Text("Sent as a prompt after the agent is created.")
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

    private var selectedExecutorTitle: String {
        guard let id = form.executorID else { return "Automatic" }
        guard let row = form.executors.first(where: { $0.id == id }) else { return id }
        return SpawnForm.executorTitle(row)
    }
}
