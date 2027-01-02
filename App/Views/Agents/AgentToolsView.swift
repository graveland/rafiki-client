import RafikiKit
import SwiftUI

/// The checklist of a fundi or claude agent's rafiki tools: its MCP servers and their tools, then
/// a fundi agent's built-in tools and skills, as the server listed them. It edits the form's
/// selection and keeps or saves only the lists that changed.
struct AgentToolsView: View {
    @Bindable var form: AgentEditForm
    /// Whether the agent has exited, so a save needs no apply notice.
    let isExited: Bool
    let onClose: () -> Void

    @State private var store: AgentToolStore?
    @State private var search = ""
    @State private var expanded: Set<String> = []
    @State private var builtinsExpanded = false
    @State private var skillsExpanded = false
    @State private var isConfirmingSave = false

    var body: some View {
        NavigationStack {
            content
                .disabled(form.isSaving)
                .safeAreaInset(edge: .bottom, spacing: 0) { status }
                .navigationTitle(AgentToolsLabel.title(isClaude: form.isClaude))
                #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar { toolbar }
        }
        #if os(macOS)
            .frame(width: 620, height: 680)
        #endif
        .task { await start() }
        .onChange(of: store?.state) { _, state in adopt(state) }
        .alert(AgentToolsLabel.saveQuestion(isClaude: form.isClaude), isPresented: $isConfirmingSave) {
            Button("Save") { Task { await save() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(form.agentToolsNotice(isExited: isExited) ?? "")
        }
        .interactiveDismissDisabled(form.blocksDismissal)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Close") {
                form.discardAgentTools()
                onClose()
            }
            .disabled(form.isSaving)
            #if os(macOS)
                .keyboardShortcut(.cancelAction)
            #endif
        }
        ToolbarItem(placement: .confirmationAction) {
            Button {
                if form.agentToolsNotice(isExited: isExited) != nil {
                    isConfirmingSave = true
                } else {
                    Task { await save() }
                }
            } label: {
                if form.isSaving {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Save")
                }
            }
            .disabled(!canConfirm)
        }
    }

    /// Whether there is a change to store: the form read the agent, the choice differs from what
    /// the agent holds, and no save is in flight.
    private var canConfirm: Bool { form.isLoaded && form.changesAgentTools && !form.isSaving }

    @ViewBuilder private var content: some View {
        if !form.isLoaded {
            if let error = form.error {
                failure(title: "Could not read the agent", message: error, retry: "Try again")
            } else {
                loading
            }
        } else {
            switch store?.state ?? .loading {
            case .loading: loading
            case .failed(let message):
                failure(title: "Could not list the agent's tools", message: message, retry: "List again")
            case .loaded: checklist
            }
        }
    }

    /// The warnings of a stored change and the error of the last call, drawn under every state of
    /// the listing so that a refresh or a failed listing does not hide them.
    @ViewBuilder private var status: some View {
        if form.showsAgentToolsStatus {
            ToolsStatusInset(warnings: form.warnings, error: form.error)
        }
    }

    private var loading: some View {
        ToolsLoadingView(text: "Asking the server what this agent could have…")
    }

    private func failure(title: String, message: String, retry: String) -> some View {
        ToolsFailureView(title: title, message: message, retry: retry) {
            listAgain()
        }
    }

    @ViewBuilder private var checklist: some View {
        if let selection = form.agentSelection {
            VStack(spacing: 0) {
                ToolsSearchField(text: $search)
                Divider()
                ScrollView {
                    rows(selection)
                        .padding(.vertical, 6)
                }
                Divider()
                footer(selection)
            }
        } else {
            loading
        }
    }

    @ViewBuilder private func rows(_ selection: AgentToolSelection) -> some View {
        let matches = selection.filtered(search)
        if matches.servers.isEmpty && matches.builtins.isEmpty && matches.skills.isEmpty {
            if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(
                    form.isClaude
                        ? "This agent has no rafiki MCP servers."
                        : "This agent has no MCP servers, built-in tools or skills."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding()
            } else {
                Text("No tools match \u{201C}\(search)\u{201D}.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding()
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(matches.servers) { server in
                    serverRow(server)
                    Divider()
                }
                if !matches.builtins.isEmpty {
                    builtinsRow(selection, tools: matches.builtins)
                    Divider()
                }
                if !matches.skills.isEmpty {
                    skillsRow(selection, skills: matches.skills)
                    Divider()
                }
            }
        }
    }

    private func serverRow(_ server: AgentToolSelection.Server) -> some View {
        let toggle: () -> Void = {
            form.agentSelection?.switchServer(server.name, chosen: server.state != .on)
        }
        return VStack(alignment: .leading, spacing: 6) {
            if server.tools.isEmpty {
                CheckRow(state: server.state, label: serverLabel(server), action: toggle) {
                    serverTitle(server)
                }
            } else {
                CheckGroup(
                    state: server.state, label: serverLabel(server), title: server.name,
                    isExpanded: expansion(server.name), action: toggle
                ) {
                    serverTitle(server)
                } content: {
                    ForEach(server.tools) { tool in
                        toolRow(tool) {
                            form.agentSelection?.switchTool(
                                tool.name, ofServer: server.name, chosen: !tool.isChosen)
                        }
                    }
                }
            }
            if !server.error.isEmpty {
                Text(server.error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 40)
            }
            if server.isHere, !server.isListed {
                Button("List again") { listAgain() }
                    .padding(.leading, 40)
                    .accessibilityLabel("List the tools of \(server.name) again")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 7)
    }

    private func toolRow(_ tool: AgentToolSelection.Tool, action: @escaping () -> Void) -> some View {
        CheckRow(state: tool.isChosen ? .on : .off, label: toolLabel(tool), action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(tool.name).font(.callout).lineLimit(1)
                    Spacer(minLength: 8)
                    if tool.isHere {
                        Text(tool.sizeText).font(.caption).monospacedDigit().foregroundStyle(
                            .secondary)
                    } else {
                        Text("not here").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !tool.detail.isEmpty {
                    Text(tool.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func builtinsRow(
        _ selection: AgentToolSelection, tools: [AgentToolSelection.Tool]
    ) -> some View {
        CheckGroup(
            state: selection.builtinsState, label: builtinsLabel(selection),
            title: "Built-in tools", isExpanded: builtinsExpansion
        ) {
            form.agentSelection?.switchBuiltins(selection.builtinsState != .on)
        } header: {
            Text("Built-in tools").font(.body).lineLimit(1)
            Spacer(minLength: 8)
            Text(
                ToolsChecklistLabel.count(
                    selection.chosenBuiltinCount, selection.builtinCount, noun: "tool")
            )
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            Text(AgentToolSelection.sizeText(selection.builtinBytes))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        } content: {
            ForEach(tools) { tool in
                toolRow(tool) {
                    form.agentSelection?.switchBuiltin(tool.name, chosen: !tool.isChosen)
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 7)
    }

    private func skillsRow(
        _ selection: AgentToolSelection, skills: [AgentToolSelection.Skill]
    ) -> some View {
        CheckGroup(
            state: selection.skillsState, label: skillsLabel(selection), title: "Skills",
            isExpanded: skillsExpansion
        ) {
            form.agentSelection?.switchSkills(selection.skillsState != .on)
        } header: {
            Text("Skills").font(.body).lineLimit(1)
            Spacer(minLength: 8)
            Text(
                ToolsChecklistLabel.count(
                    selection.chosenSkillCount, selection.skillCount, noun: "skill")
            )
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
        } content: {
            ForEach(skills) { skill in
                skillRow(skill) {
                    form.agentSelection?.switchSkill(skill.name, chosen: !skill.isChosen)
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 7)
    }

    private func skillRow(_ skill: AgentToolSelection.Skill, action: @escaping () -> Void) -> some View {
        CheckRow(state: skill.isChosen ? .on : .off, label: skillLabel(skill), action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(skill.name).font(.callout).lineLimit(1)
                    Spacer(minLength: 8)
                    if !skill.isHere {
                        Text("not here").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !skill.detail.isEmpty {
                    Text(skill.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func serverTitle(_ server: AgentToolSelection.Server) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(server.name).font(.body).lineLimit(1)
            Spacer(minLength: 8)
            if !server.isHere {
                Text("not here").font(.caption).foregroundStyle(.secondary)
            } else {
                if !server.countText.isEmpty {
                    Text(server.countText)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                if !server.sizeText.isEmpty {
                    Text(server.sizeText)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func footer(_ selection: AgentToolSelection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(footerSummary(selection))
                    .font(.callout)
                    .monospacedDigit()
                Text("Sizes are estimates.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("List again") { listAgain() }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    /// The chosen tools and skills in one line with the estimated size they take.
    private func footerSummary(_ selection: AgentToolSelection) -> String {
        var parts = [
            "\(ToolsChecklistLabel.count(selection.chosenCount, selection.totalCount, noun: "tool")) chosen"
        ]
        if selection.skillCount > 0 {
            let skills = ToolsChecklistLabel.count(
                selection.chosenSkillCount, selection.skillCount, noun: "skill")
            parts.append("\(skills) chosen")
        }
        parts.append("\(selection.chosenSizeText) tokens estimated")
        return parts.joined(separator: ", ")
    }

    // MARK: - Loading

    private func start() async {
        guard store == nil else { return }
        if !form.isLoaded {
            await form.prepareAgentTools()
            guard !Task.isCancelled else { return }
        }
        guard form.isLoaded else { return }
        let store = AgentToolStore(client: form.client)
        self.store = store
        store.load(childID: form.id)
    }

    private func listAgain() {
        guard form.isLoaded else {
            Task { await start() }
            return
        }
        store?.load(childID: form.id, refresh: true)
    }

    /// Installs a listing once, then keeps the choice across a newer listing.
    private func adopt(_ state: AgentToolStore.State?) {
        guard case .loaded(let listing)? = state else { return }
        form.adoptAgentListing(listing)
    }

    private func save() async {
        if await form.saveAgentTools(), form.warnings.isEmpty { onClose() }
    }

    // MARK: - Expanding

    private func expansion(_ name: String) -> Binding<Bool> {
        Binding(
            get: { !search.isEmpty || expanded.contains(name) },
            set: { open in
                guard search.isEmpty else { return }
                if open { expanded.insert(name) } else { expanded.remove(name) }
            })
    }

    private var builtinsExpansion: Binding<Bool> {
        Binding(
            get: { !search.isEmpty || builtinsExpanded },
            set: { open in
                guard search.isEmpty else { return }
                builtinsExpanded = open
            })
    }

    private var skillsExpansion: Binding<Bool> {
        Binding(
            get: { !search.isEmpty || skillsExpanded },
            set: { open in
                guard search.isEmpty else { return }
                skillsExpanded = open
            })
    }

    // MARK: - Labels

    private func serverLabel(_ server: AgentToolSelection.Server) -> String {
        let state = ToolsChecklistLabel.stateWord(server.state)
        if !server.isHere { return "\(server.name), \(state), not here" }
        guard server.isListed else { return "\(server.name), \(state), size not known" }
        return "\(server.name), \(state), \(server.countText), \(server.sizeText) tokens estimated"
    }

    private func toolLabel(_ tool: AgentToolSelection.Tool) -> String {
        let state = tool.isChosen ? "chosen" : "not chosen"
        if !tool.isHere { return "\(tool.name), \(state), not here" }
        return "\(tool.name), \(state), \(tool.sizeText) tokens estimated"
    }

    private func skillLabel(_ skill: AgentToolSelection.Skill) -> String {
        let state = skill.isChosen ? "chosen" : "not chosen"
        if !skill.isHere { return "\(skill.name), \(state), not here" }
        return "\(skill.name), \(state)"
    }

    private func builtinsLabel(_ selection: AgentToolSelection) -> String {
        let state = ToolsChecklistLabel.stateWord(selection.builtinsState)
        let count = ToolsChecklistLabel.count(
            selection.chosenBuiltinCount, selection.builtinCount, noun: "tool")
        let size = AgentToolSelection.sizeText(selection.builtinBytes)
        return "Built-in tools, \(state), \(count), \(size) tokens estimated"
    }

    private func skillsLabel(_ selection: AgentToolSelection) -> String {
        let state = ToolsChecklistLabel.stateWord(selection.skillsState)
        let count = ToolsChecklistLabel.count(
            selection.chosenSkillCount, selection.skillCount, noun: "skill")
        return "Skills, \(state), \(count)"
    }
}

/// What the edit dialog's row, the checklist's title and the question before a save call an
/// agent's rafiki tools: a fundi agent chooses its built-in tools, MCP servers and skills, a
/// claude agent its rafiki MCP servers alone.
enum AgentToolsLabel {
    static func title(isClaude: Bool) -> String {
        isClaude ? "Rafiki MCP servers" : "Tools"
    }

    static func saveQuestion(isClaude: Bool) -> String {
        isClaude ? "Save rafiki MCP servers?" : "Save tools?"
    }

    static func footer(isClaude: Bool) -> String {
        isClaude
            ? "The rafiki MCP servers this agent reaches through the gateway."
            : "The MCP servers, built-in tools and skills this agent may use."
    }
}
