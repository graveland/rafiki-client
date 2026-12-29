import RafikiKit
import SwiftUI

/// The checklist of Claude Code's own tools for a claude agent: its MCP servers and their tools,
/// then its built-in tools, as the machine listed them. It edits the owner's selection and keeps
/// or saves only the two lists that changed.
struct ClaudeToolsView<Form: ClaudeToolsChoosing>: View {
    @Bindable var form: Form
    /// Whether the agent has exited, so a save needs no restart notice.
    let isExited: Bool
    /// The server whose row opens, or nil for none.
    var opensAt: String? = nil
    let onClose: () -> Void

    @State private var store: ClaudeToolStore?
    @State private var search = ""
    @State private var expanded: Set<String> = []
    @State private var builtinsExpanded = false
    @State private var opened = false
    @State private var isConfirmingRestart = false

    var body: some View {
        NavigationStack {
            content
                .disabled(form.claudeBusy)
                .safeAreaInset(edge: .bottom, spacing: 0) { status }
                .navigationTitle("Claude's own tools")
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
        .alert("Save Claude's tools?", isPresented: $isConfirmingRestart) {
            Button("Save") { Task { await save() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(AgentEditForm.claudeRestartNotice)
        }
        .interactiveDismissDisabled(form.claudeBlocksDismissal)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Close") {
                form.discardClaudeTools()
                onClose()
            }
            .disabled(form.claudeBusy)
            #if os(macOS)
                .keyboardShortcut(.cancelAction)
            #endif
        }
        ToolbarItem(placement: .confirmationAction) {
            Button {
                if form.claudeRestartNotice(isExited: isExited) != nil {
                    isConfirmingRestart = true
                } else {
                    Task { await save() }
                }
            } label: {
                if form.claudeBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Text(form.claudeConfirmTitle)
                }
            }
            .disabled(!form.claudeCanConfirm)
        }
    }

    @ViewBuilder private var content: some View {
        if !form.claudeReady {
            if let error = form.claudeLoadError {
                failure(title: "Could not read the agent", message: error, retry: "Try again")
            } else {
                loading
            }
        } else if let problem = form.claudeListingProblem {
            notice(problem)
        } else {
            switch store?.state ?? .loading {
            case .loading: loading
            case .failed(let message):
                failure(title: "Could not list Claude's tools", message: message, retry: "List again")
            case .loaded: checklist
            }
        }
    }

    /// The warnings of a stored change and the error of the last call, drawn under every state of
    /// the listing so that a refresh or a failed listing does not hide them.
    @ViewBuilder private var status: some View {
        if form.showsClaudeToolsStatus {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(form.claudeWarnings.enumerated()), id: \.offset) { _, warning in
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = form.claudeError {
                    Text(error)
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

    private var loading: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Asking \(form.claudeMachine) what Claude Code has…")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func notice(_ text: String) -> some View {
        ContentUnavailableView {
            Label("Claude's own tools", systemImage: "folder")
        } description: {
            Text(text)
        }
    }

    private func failure(title: String, message: String, retry: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button(retry) { listAgain() }
        }
    }

    @ViewBuilder private var checklist: some View {
        if let selection = form.claudeSelection {
            VStack(spacing: 0) {
                searchField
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

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search by name", text: $search)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                #endif
            if !search.isEmpty {
                Button {
                    search = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    @ViewBuilder private func rows(_ selection: ClaudeToolSelection) -> some View {
        let matches = selection.filtered(search)
        if matches.servers.isEmpty && matches.builtins.isEmpty {
            if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Claude Code has no MCP servers or built-in tools here.")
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
            }
        }
    }

    private func serverRow(_ server: ClaudeToolSelection.Server) -> some View {
        let toggle: () -> Void = {
            form.claudeSelection?.switchServer(server.name, chosen: server.state != .on)
        }
        return Group {
            if server.tools.isEmpty {
                CheckRow(state: server.state, label: serverLabel(server), action: toggle) {
                    serverTitle(server)
                }
            } else {
                CheckGroup(
                    state: server.state, label: serverLabel(server), title: server.title,
                    isExpanded: expansion(server.name), action: toggle
                ) {
                    serverTitle(server)
                } content: {
                    ForEach(server.tools) { tool in
                        toolRow(tool) {
                            form.claudeSelection?.switchTool(
                                tool.name, ofServer: server.name, chosen: !tool.isChosen)
                        }
                    }
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 7)
    }

    private func toolRow(
        _ tool: ClaudeToolSelection.Tool, action: @escaping () -> Void
    ) -> some View {
        CheckRow(state: tool.isChosen ? .on : .off, label: toolLabel(tool), action: action) {
            Text(tool.name).font(.callout).lineLimit(1)
            Spacer(minLength: 8)
            if tool.isHere {
                Text(tool.sizeText).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            } else {
                Text("not here").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func builtinsRow(
        _ selection: ClaudeToolSelection, tools: [ClaudeToolSelection.Tool]
    ) -> some View {
        CheckGroup(
            state: selection.builtinsState, label: builtinsLabel(selection),
            title: "Built-in tools", isExpanded: builtinsExpansion
        ) {
            form.claudeSelection?.switchBuiltins(selection.builtinsState != .on)
        } header: {
            Text("Built-in tools").font(.body).lineLimit(1)
            Spacer(minLength: 8)
            Text(countText(selection.chosenBuiltinCount, selection.builtinCount))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Text(ClaudeToolSelection.sizeText(selection.builtinBytes))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        } content: {
            ForEach(tools) { tool in
                toolRow(tool) {
                    form.claudeSelection?.switchBuiltin(tool.name, chosen: !tool.isChosen)
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 7)
    }

    private func serverTitle(_ server: ClaudeToolSelection.Server) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(server.title).font(.body).lineLimit(1)
            Spacer(minLength: 8)
            if !server.isHere {
                Text("not here").font(.caption).foregroundStyle(.secondary)
            } else if server.tools.isEmpty {
                Text(server.status.isEmpty ? "no tools" : server.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(server.countText)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Text(server.sizeText)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func footer(_ selection: ClaudeToolSelection) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    "\(countText(selection.chosenCount, selection.totalCount)) chosen, "
                        + "\(selection.chosenSizeText) tokens estimated"
                )
                .font(.callout)
                .monospacedDigit()
                if let at = selection.listedAt {
                    Text("Listed \(CachedAge.text(since: at, now: .now)). Sizes are estimates.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Sizes are estimates.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if let resetTitle = form.claudeResetTitle {
                Button(resetTitle) { form.resetClaudeTools() }
            }
            Button("List again") { listAgain() }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    // MARK: - Loading

    private func start() async {
        guard store == nil else { return }
        if !form.claudeReady {
            await form.prepareClaudeTools()
            guard !Task.isCancelled else { return }
        }
        guard form.claudeReady, let target = form.claudeListingTarget else { return }
        let store = ClaudeToolStore(client: form.client)
        self.store = store
        store.load(target: target)
    }

    private func listAgain() {
        guard form.claudeReady else {
            Task { await start() }
            return
        }
        guard let target = form.claudeListingTarget else { return }
        store?.load(target: target, refresh: true)
    }

    /// Installs a listing once, then keeps the choice across a newer listing.
    private func adopt(_ state: ClaudeToolStore.State?) {
        guard case .loaded(let listing)? = state else { return }
        form.adoptClaudeListing(listing)
        if !opened, let opensAt, listing.servers.contains(where: { $0.name == opensAt }) {
            expanded.insert(opensAt)
            opened = true
        }
    }

    private func save() async {
        if await form.confirmClaudeTools(), form.claudeWarnings.isEmpty { onClose() }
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

    // MARK: - Labels

    private func countText(_ chosen: Int, _ total: Int) -> String {
        "\(chosen) of \(total) tool\(total == 1 ? "" : "s")"
    }

    private func stateWord(_ state: ClaudeToolSelection.State) -> String {
        switch state {
        case .on: "chosen"
        case .some: "partly chosen"
        case .off: "not chosen"
        }
    }

    private func serverLabel(_ server: ClaudeToolSelection.Server) -> String {
        let state = stateWord(server.state)
        if !server.isHere { return "\(server.title), \(state), not here" }
        if server.tools.isEmpty {
            return "\(server.title), \(state), \(server.status.isEmpty ? "no tools" : server.status)"
        }
        return "\(server.title), \(state), \(server.countText), \(server.sizeText) tokens estimated"
    }

    private func toolLabel(_ tool: ClaudeToolSelection.Tool) -> String {
        let state = tool.isChosen ? "chosen" : "not chosen"
        if !tool.isHere { return "\(tool.name), \(state), not here" }
        return "\(tool.name), \(state), \(tool.sizeText) tokens estimated"
    }

    private func builtinsLabel(_ selection: ClaudeToolSelection) -> String {
        let state = stateWord(selection.builtinsState)
        let count = countText(selection.chosenBuiltinCount, selection.builtinCount)
        let size = ClaudeToolSelection.sizeText(selection.builtinBytes)
        return "Built-in tools, \(state), \(count), \(size) tokens estimated"
    }
}

/// A row that is one checkbox: a click anywhere on it switches it.
private struct CheckRow<Label: View>: View {
    let state: ClaudeToolSelection.State
    let label: String
    let action: () -> Void
    @ViewBuilder let content: Label

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                CheckMark(state: state)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// A checkbox with a row beside it that opens its tools.
///
/// Not a DisclosureGroup: on macOS that takes the clicks on a control to its left.
private struct CheckGroup<Header: View, Content: View>: View {
    let state: ClaudeToolSelection.State
    let label: String
    let title: String
    @Binding var isExpanded: Bool
    let action: () -> Void
    @ViewBuilder let header: Header
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button(action: action) {
                    CheckMark(state: state).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label)
                Button {
                    isExpanded.toggle()
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        header
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Tools of \(title)")
                .accessibilityValue(isExpanded ? "expanded" : "collapsed")
            }
            if isExpanded {
                VStack(alignment: .leading, spacing: 6) { content }
                    .padding(.leading, 40)
            }
        }
    }
}

/// The mark of a checkbox: all, some or none of a group's tools.
private struct CheckMark: View {
    let state: ClaudeToolSelection.State

    var body: some View {
        Image(systemName: symbol)
            .font(.body)
            .foregroundStyle(state == .off ? Color.secondary : Color.accentColor)
            .accessibilityHidden(true)
    }

    private var symbol: String {
        switch state {
        case .on: "checkmark.square.fill"
        case .some: "minus.square.fill"
        case .off: "square"
        }
    }
}
