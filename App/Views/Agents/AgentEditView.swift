import RafikiKit
import SwiftUI

/// One dialog for an agent's name, budget and settings.
struct AgentEditView: View {
    @Bindable var form: AgentEditForm
    /// Whether the agent has exited, so a change to its tools needs no notice before a save.
    let isExited: Bool
    let onClose: () -> Void
    @State private var isPickingModel = false
    @State private var isPickingTools = false
    @State private var isPickingAgentTools = false
    @State private var isPickingSecrets = false
    @State private var confirmNotice: String?

    var body: some View {
        NavigationStack {
            Group {
                if form.isLoaded {
                    Form { fields }
                        .formStyle(.grouped)
                        .disabled(form.isSaving)
                } else if form.error == nil {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("Could not read the agent", systemImage: "exclamationmark.triangle")
                    } actions: {
                        Button("Try again") { Task { await form.load() } }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { status }
            .sheet(isPresented: $isPickingModel) {
                ModelPickerView(form: form) { isPickingModel = false }
            }
            .sheet(isPresented: $isPickingTools) {
                ClaudeToolsView(form: form, isExited: isExited) { isPickingTools = false }
            }
            .sheet(isPresented: $isPickingAgentTools) {
                AgentToolsView(form: form, isExited: isExited) { isPickingAgentTools = false }
            }
            .alert("Save changes?", isPresented: showingConfirmNotice) {
                Button("Save") { Task { await form.save() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(confirmNotice ?? "")
            }
            .navigationTitle("Edit \(form.title)")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(form.closeTitle, action: onClose)
                        .disabled(form.isSaving)
                        #if os(macOS)
                            .keyboardShortcut(.cancelAction)
                        #endif
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        if let notice = form.claudeRestartNotice(isExited: isExited)
                            ?? form.agentToolsNotice(isExited: isExited)
                        {
                            confirmNotice = notice
                        } else {
                            Task { await form.save() }
                        }
                    } label: {
                        if form.isSaving { ProgressView().controlSize(.small) } else { Text("Save") }
                    }
                    .disabled(!form.hasChanges || form.problem != nil || form.isSaving)
                }
            }
            .task { await form.load() }
            .onChange(of: form.isDone) { _, done in
                if done && !form.hasWarnings { onClose() }
            }
        }
        #if os(macOS)
            .frame(width: 540, height: 640)
        #endif
        .interactiveDismissDisabled(form.blocksDismissal)
    }

    /// Whether the dialog shows the question a save asks first, with the notice it must say.
    private var showingConfirmNotice: Binding<Bool> {
        Binding(
            get: { confirmNotice != nil },
            set: { if !$0 { confirmNotice = nil } })
    }

    @ViewBuilder private var status: some View {
        if form.hasWarnings || form.error != nil || form.problem != nil {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(form.warnings.enumerated()), id: \.offset) { _, warning in
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let text = form.error ?? form.problem {
                    Text(text)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    @ViewBuilder private var fields: some View {
        Section {
            FormTextField("Name", text: $form.name, prompt: "Unnamed")
            if form.hasModel {
                ModelRow(title: form.modelTitle) { isPickingModel = true }
            }
        } footer: {
            if let change = form.modelChange { FormFooter(change) }
        }

        if form.isClaude {
            Section {
                Button {
                    isPickingTools = true
                } label: {
                    ChoiceLabel(title: "Claude's own tools", value: form.claudeToolsSummary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Claude's own tools, \(form.claudeToolsSummary)")
            } footer: {
                FormFooter(
                    "The MCP servers and built-in tools Claude Code loads into every turn."
                )
            }
        }

        if form.hasAgentTools {
            Section {
                Button {
                    isPickingAgentTools = true
                } label: {
                    ChoiceLabel(
                        title: AgentToolsLabel.title(isClaude: form.isClaude),
                        value: form.agentToolsSummary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    "\(AgentToolsLabel.title(isClaude: form.isClaude)), \(form.agentToolsSummary)")
            } footer: {
                FormFooter(AgentToolsLabel.footer(isClaude: form.isClaude))
            }
        }

        Section {
            if let spent = AgentRowText.costText(form.spent) {
                LabeledContent("Spent", value: spent)
            }
            FormTextField("Budget in USD", text: $form.budget, prompt: "No limit")
                #if os(iOS)
                    .keyboardType(.decimalPad)
                #endif
            FormTextField("Subagents at once", text: $form.maxChildren, prompt: "Unchanged")
                #if os(iOS)
                    .keyboardType(.numberPad)
                #endif
        } header: {
            Text("Budget")
        } footer: {
            FormFooter("The budget covers the agent and everything it spawns.")
        }

        Section {
            if form.hasParent {
                Picker("Wakes its parent", selection: $form.onlyResults) {
                    Text("After every turn").tag(false)
                    Text("Only with a result").tag(true)
                }
            }
            Picker("Context warning", selection: $form.contextWarning) {
                ForEach(form.contextWarningChoices, id: \.self) {
                    Text(AgentEditForm.contextWarningTitle($0)).tag($0)
                }
            }
            Button {
                isPickingSecrets = true
            } label: {
                ChoiceLabel(title: "Secrets", value: form.secretsSummary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Secrets, \(form.secretsSummary)")
            .sheet(isPresented: $isPickingSecrets) {
                NameChecklistView(
                    title: "Secrets", list: $form.secrets, known: form.secretNames,
                    isComplete: !form.secretNames.isEmpty
                ) {
                    isPickingSecrets = false
                }
            }
        } header: {
            Text("Settings")
        } footer: {
            FormFooter("Secrets can also be patterns such as aws-*, or all. Type one in the list to add it.")
        }

        Section {
            Toggle("All executors", isOn: $form.allExecutors)
            if !form.allExecutors {
                ForEach(form.executors) { executor in
                    Toggle(
                        executor.title,
                        isOn: Binding(
                            get: { form.chosenExecutors.contains(executor.id) },
                            set: { form.setExecutor(executor.id, chosen: $0) }))
                }
            }
        } header: {
            Text("Executors")
        } footer: {
            if form.usesSelector {
                FormFooter("A selector picks this agent's executors. Choosing here replaces it.")
            }
        }

        if !form.keyNames.isEmpty {
            Section("Provider keys") {
                ForEach(form.keyNames.keys.sorted(), id: \.self) { provider in
                    let current = form.providerKeys[provider] ?? ""
                    let names = form.keyNames[provider] ?? []
                    Picker(
                        provider,
                        selection: Binding(
                            get: { current }, set: { form.providerKeys[provider] = $0 })
                    ) {
                        if current.isEmpty { Text("Not chosen").tag("") }
                        ForEach(names, id: \.self) { Text($0).tag($0) }
                        if !current.isEmpty, !names.contains(current) {
                            Text("\(current) (missing)").tag(current)
                        }
                    }
                }
            }
        }

        if form.hasRouting {
            Section {
                LabeledContent("Current", value: form.routing.isEmpty ? "None" : form.routing)
                FormTextField("Change", text: $form.routingChange, prompt: "prefer=fireworks")
                    .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                    #endif
            } header: {
                Text("Routing")
            } footer: {
                FormFooter("Adds to the current routing, or replaces the parts it names.")
            }
        }
    }
}

/// A text field with its name in front, which the iOS form does not draw by itself.
struct FormTextField: View {
    let title: String
    @Binding var text: String
    let prompt: String
    #if os(iOS)
        @FocusState private var isFocused: Bool
    #endif

    init(_ title: String, text: Binding<String>, prompt: String) {
        self.title = title
        self._text = text
        self.prompt = prompt
    }

    var body: some View {
        #if os(macOS)
            TextField(title, text: $text, prompt: Text(prompt))
        #else
            HStack(spacing: 12) {
                Text(title).layoutPriority(1)
                TextField(title, text: $text, prompt: Text(prompt))
                    .multilineTextAlignment(.trailing)
                    .focused($isFocused)
            }
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
        #endif
    }
}

struct FormFooter: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
