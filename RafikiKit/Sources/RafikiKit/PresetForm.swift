import Foundation
import Observation
import RafikiSDK

/// What the names of presets mean to the app.
public enum PresetNames {
    /// A `group:role` preset is a seat that agents dispatch workers to. The operator's own
    /// presets have no colon.
    public static func isSeat(_ name: String) -> Bool { name.contains(":") }

    /// The operator's own presets, then the seats by group.
    public static func split(
        _ rows: [Rafiki_V1_PresetRow]
    ) -> (own: [Rafiki_V1_PresetRow], groups: [(name: String, rows: [Rafiki_V1_PresetRow])]) {
        let sorted = rows.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let seats = Dictionary(grouping: sorted.filter { isSeat($0.name) }) { row in
            String(row.name.prefix { $0 != ":" })
        }
        return (
            sorted.filter { !isSeat($0.name) },
            seats.keys.sorted().map { ($0, seats[$0] ?? []) }
        )
    }

    /// Why the daemon would refuse the name, or nil.
    public static func problem(_ name: String) -> String? {
        if name.isEmpty { return "Enter a name for the preset." }
        let parts = name.split(separator: ":", omittingEmptySubsequences: false)
        let allowed = name.unicodeScalars.allSatisfy {
            $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil)
                || "._-:".unicodeScalars.contains($0)
        }
        if name.count > 64 || parts.count > 2 || parts.contains("") || !allowed {
            return "A preset name has letters, digits, dots, dashes and underscores, at most 64."
        }
        return nil
    }
}

/// A list a preset may leave open: not set, set to nothing, or set to these names.
public struct PresetList: Equatable, Sendable {
    public enum Mode: Hashable, Sendable, CaseIterable { case unset, none, only }

    public var mode: Mode
    /// Kept while another mode is chosen, so that switching back loses nothing.
    public var names: [String]

    init(_ list: Rafiki_V1_StringList?) {
        names = list?.items ?? []
        mode = list == nil ? .unset : names.isEmpty ? .none : .only
    }

    var list: Rafiki_V1_StringList? {
        switch mode {
        case .unset: nil
        case .none: .init()
        case .only: .with { $0.items = names }
        }
    }

    public mutating func toggle(_ name: String) {
        if let index = names.firstIndex(of: name) {
            names.remove(at: index)
        } else {
            names.append(name)
        }
    }

    /// Adds the name at the end when it is not already there.
    public mutating func include(_ name: String) {
        if !names.contains(name) { names.append(name) }
    }

    /// The row that opens the checklist: the names when there are one or two, a count for more,
    /// and "None yet" for an empty list.
    public var summary: String {
        if names.isEmpty { return "None yet" }
        if names.count <= 2 { return names.joined(separator: ", ") }
        return "\(names.count) names"
    }
}

/// The rows a checklist of one preset list draws, and what a search offers to add. A row keeps
/// its place once drawn, so ticking or unticking a name never moves or drops a row; a name the
/// operator adds gets a new row at the end.
public struct NameChecklist: Equatable, Sendable {
    /// One name as the checklist draws it.
    public struct Row: Identifiable, Equatable, Sendable {
        public let name: String
        /// False for a name the server did not list.
        public fileprivate(set) var isKnown: Bool
        /// The note beside a name the server does not know.
        public fileprivate(set) var note: String?

        public var id: String { name }
    }

    /// The names the server knows, then every stored name it does not know, each once.
    public private(set) var rows: [Row] = []
    /// Whether a name missing from the known ones is a mistake. False where the known names are
    /// only examples.
    private let isComplete: Bool

    public init(known: [String], names: [String], isComplete: Bool = true) {
        self.isComplete = isComplete
        learn(known)
        for name in names { include(name) }
    }

    /// Takes the names of the server when they arrive after the checklist opened: rows that are
    /// there stay in place, and the others follow.
    public mutating func learn(_ known: [String]) {
        for name in known {
            if let at = rows.firstIndex(where: { $0.name == name }) {
                rows[at].isKnown = true
                rows[at].note = nil
            } else {
                rows.append(Row(name: name, isKnown: true, note: nil))
            }
        }
    }

    /// Adds the row for a name the operator just added to the list, at the end, when it has no
    /// row yet. The name is one the server did not list, which is no news for a pattern.
    public mutating func include(_ name: String) {
        guard !rows.contains(where: { $0.name == name }) else { return }
        let isPattern = name == "all" || name.contains("*")
        rows.append(
            Row(
                name: name, isKnown: false,
                note: isComplete && !isPattern ? "not known here" : nil))
    }

    /// The rows a search leaves, matched by name without regard to case. An empty search keeps
    /// every row.
    public func matches(_ search: String) -> [Row] {
        let needle = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return rows }
        return rows.filter { $0.name.lowercased().contains(needle) }
    }

    /// The name a search offers to add, or nil. Text that is already a row is not offered again,
    /// and text that is only spaces offers nothing.
    public func offeredName(_ search: String) -> String? {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard !rows.contains(where: { $0.name == text }) else { return nil }
        return text
    }
}

/// The editor of one preset.
///
/// A save writes the whole preset, so the form edits the row it read: a field it does not know
/// goes back as it came.
@MainActor @Observable
public final class PresetForm: Identifiable, ModelChoosing, ClaudeToolsChoosing {
    public struct Label: Identifiable, Equatable {
        public let id = UUID()
        public var key: String
        public var value: String
    }

    public struct Pin: Identifiable, Equatable {
        public let id = UUID()
        public var isMemory: Bool
        /// The text to pin, or the path of the memory.
        public var content: String
        public var why: String
    }

    public enum ContextFiles: Hashable, CaseIterable { case unset, on, off }

    /// Replaced when a new session opens: the old client is shut down.
    public var client: RafikiClient
    /// The fields that a control binds to directly.
    public var draft: Rafiki_V1_PresetRow {
        didSet {
            guard
                draft.kind != oldValue.kind || draft.executor != oldValue.executor
                    || draft.workspaceTools != oldValue.workspaceTools
            else { return }
            claudeValuesChanged()
        }
    }
    /// USD in the operator's number format. Empty is not set.
    public var budget: String
    public var maxChildren: String
    public var maxDepth: String
    public var tools: PresetList
    public var skills: PresetList
    public var mcpServers: PresetList
    public var secrets: PresetList
    public var labels: [Label]
    public var pins: [Pin]
    public var modelQuery: ModelQuery {
        didSet { modelQuery.save(in: defaults) }
    }
    /// The directory a checklist of Claude's own tools lists in. It is not part of the preset.
    public var cwd: String {
        didSet { if cwd != oldValue { claudeValuesChanged() } }
    }
    /// Claude Code's own tools being chosen, once a listing arrived.
    public var claudeSelection: ClaudeToolSelection?
    /// The daemon's answer for a planned spawn without a chosen list.
    public private(set) var claudeChoice: ClaudeToolChoice?
    /// Whether the server cannot answer what Claude's own tools would be.
    public private(set) var claudeNeedsNewerServer = false

    public private(set) var models: [Rafiki_V1_ModelRow] = []
    public private(set) var loadError: String?
    public private(set) var skillNames: [String] = []
    public private(set) var serverNames: [String] = []
    public private(set) var secretNames: [String] = []
    /// The names of the operator's keys, for each provider with one.
    public private(set) var keyNames: [String: [String]] = [:]
    /// The built-in tools of the server. From a server that does not list them, the names that any
    /// preset holds.
    public private(set) var toolNames: [String]
    /// What each tool does, for the ones the server lists.
    public private(set) var toolSummaries: [String: String] = [:]
    /// Whether `toolNames` is every tool there is, not only examples.
    public var knowsEveryTool: Bool { !toolSummaries.isEmpty }
    public private(set) var isSaving = false
    /// The preset as the daemon stored it.
    public private(set) var saved: Rafiki_V1_PresetRow?
    public private(set) var error: String?

    /// Nil for a preset that does not exist yet.
    private let original: Rafiki_V1_PresetRow?
    private let opened: Rafiki_V1_PresetRow
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var modelGeneration = 0
    @ObservationIgnored private var claudeChoiceGeneration = 0
    @ObservationIgnored private var claudeChoiceTask: Task<Void, Never>?

    /// Edits `row`, or makes a new preset that starts as `row`. The directory a checklist lists
    /// in starts at the last one used on `server`.
    public init(
        _ row: Rafiki_V1_PresetRow, isNew: Bool, known: [Rafiki_V1_PresetRow], client: RafikiClient,
        defaults: UserDefaults, server: UUID
    ) {
        var row = row
        if row.kind.isEmpty { row.kind = "fundi" }
        if isNew {
            row.clearCreatedAt()
            row.version = 0
            row.writtenByChild = ""
        }
        self.client = client
        self.defaults = defaults
        self.original = isNew ? nil : row
        self.modelQuery = .saved(in: defaults)
        self.toolNames = Set((known + [row]).flatMap { $0.tools.items }).sorted()
        draft = row
        cwd = SpawnForm.loadRecentDirectories(defaults: defaults, server: server).first ?? ""
        budget = row.hasMaxCost ? SpawnForm.number(row.maxCost) : ""
        maxChildren = row.hasMaxChildren ? "\(row.maxChildren)" : ""
        maxDepth = row.hasMaxDepth ? "\(row.maxDepth)" : ""
        tools = PresetList(row.hasTools ? row.tools : nil)
        skills = PresetList(row.hasSkills ? row.skills : nil)
        mcpServers = PresetList(row.hasMcpServers ? row.mcpServers : nil)
        secrets = PresetList(row.hasSecrets ? row.secrets : nil)
        labels = row.labels.sorted { $0.key < $1.key }.map { Label(key: $0.key, value: $0.value) }
        pins = row.pins.map {
            Pin(
                isMemory: !$0.memoryPath.isEmpty, content: $0.memoryPath.isEmpty ? $0.text : $0.memoryPath,
                why: $0.why)
        }
        opened = row
    }

    isolated deinit { claudeChoiceTask?.cancel() }

    public var isNew: Bool { original == nil }
    public var isSeat: Bool { PresetNames.isSeat(draft.name) }
    public var title: String { original?.name ?? "New preset" }

    // MARK: - Lists

    public func load() async {
        let client = client
        async let skills = PresetCalls.skills(client)
        async let servers = PresetCalls.servers(client)
        async let secrets = PresetCalls.secrets(client)
        async let tools = PresetCalls.tools(client)
        async let keys = PresetCalls.keys(client)
        await loadModels()
        skillNames = await skills
        serverNames = await servers
        secretNames = await secrets
        let listed = await tools
        if !listed.isEmpty {
            toolNames = listed.map(\.name)
            toolSummaries = Dictionary(listed.map { ($0.name, $0.summary) }) { first, _ in first }
        }
        keyNames = await keys
        claudeValuesChanged(immediately: true)
    }

    private func loadModels() async {
        modelGeneration += 1
        let generation = modelGeneration
        guard hasModel else {
            models = []
            return
        }
        let listed = await AgentModels.list(client, kind: kind)
        guard generation == modelGeneration else { return }
        models = listed.rows
        loadError = listed.error
    }

    // MARK: - Kind and model

    public var kind: String { draft.kind }

    /// Changes the kind. A model that the new kind cannot use goes with the old one.
    public func setKind(_ kind: String) async {
        guard kind != draft.kind else { return }
        draft.kind = kind
        await loadModels()
        guard draft.kind == kind else { return }
        if loadError == nil, !model.isEmpty, !models.contains(where: { $0.id == model }) { model = "" }
    }

    /// A script runs no model.
    public var hasModel: Bool { kind != "script" }
    /// Thinking, tools, skills, instruction files and a whole system prompt are fundi's alone.
    public var isFundi: Bool { kind == "fundi" }

    public var model: String {
        get { draft.model }
        set {
            guard newValue != draft.model else { return }
            draft.model = newValue
            // The provider was chosen for the model it came with.
            draft.provider = ""
        }
    }
    public var recentModels: [Rafiki_V1_ModelRow] { [] }
    public var emptyModelTitle: String? { "Default" }
    public var modelTitle: String {
        guard !model.isEmpty else { return "Default" }
        return models.first { $0.id == model }.map(ModelFacts.title) ?? model
    }

    // MARK: - Claude's own tools

    /// Whether the form shows the row for Claude Code's own tools: a claude preset.
    public var showsClaudeToolsRow: Bool { kind == "claude" }

    /// The preset's claude_mcp_servers list, or nil when it is unset.
    private var storedServers: [String]? {
        draft.hasClaudeMcpServers ? draft.claudeMcpServers.items : nil
    }

    /// The preset's claude_tools list, or nil when it is unset.
    private var storedTools: [String]? {
        draft.hasClaudeTools ? draft.claudeTools.items : nil
    }

    /// What the row shows: the preset's two lists, "Default" when neither is set.
    public var claudeToolsSummary: String {
        guard showsClaudeToolsRow else { return "" }
        if claudeNeedsNewerServer { return "Needs a newer server" }
        return ClaudeToolSelection.presetSummary(servers: storedServers, tools: storedTools)
    }

    /// The machine the daemon names for the planned spawn, or "this machine" when it names none.
    public var claudeMachine: String {
        for name in [claudeChoice?.machine ?? "", claudeSelection?.listing.machine ?? ""] {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "this machine"
    }

    /// The planned spawn a listing asks for: a claude agent in the directory with this preset's
    /// executor rule and workspace tools. It never carries the preset's name, because the row
    /// being edited is not the stored one, and it carries neither list so that the daemon answers
    /// its default.
    private func plannedSpawn() -> Rafiki_V1_SpawnRequest {
        var request = Rafiki_V1_SpawnRequest()
        request.kind = kind
        request.cwd = Self.clean(cwd)
        request.executorSelector = Self.clean(draft.executor)
        request.workspaceTools = Self.clean(draft.workspaceTools)
        return request
    }

    /// Asks what the daemon gives a planned spawn without the two lists, so that it answers its
    /// default. A newer answer wins; an answer for older values is dropped.
    private func claudeValuesChanged(immediately: Bool = false) {
        claudeChoiceTask?.cancel()
        claudeChoiceGeneration += 1
        let generation = claudeChoiceGeneration
        claudeChoice = nil
        guard showsClaudeToolsRow else {
            claudeNeedsNewerServer = false
            return
        }
        let client = self.client
        let spawn = plannedSpawn()
        claudeChoiceTask = Task { @MainActor [weak self] in
            if !immediately {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            let answer = await ClaudeToolChoiceCalls.read(client: client, spawn: spawn)
            guard let self, self.claudeChoiceGeneration == generation else { return }
            switch answer {
            case .choice(let choice):
                self.claudeChoice = choice
                self.claudeNeedsNewerServer = false
                self.rebaseClaudeSelection()
            case .needsNewerServer:
                self.claudeChoice = nil
                self.claudeNeedsNewerServer = true
            case .failed:
                break
            }
        }
    }

    /// The daemon's default lists for this planned spawn: the answer to the choice query, or the
    /// listing's when the query has not answered.
    private func daemonClaudeLists(
        _ listing: ClaudeToolListing
    ) -> (servers: [String]?, tools: [String]?) {
        if let choice = claudeChoice { return (choice.servers, choice.tools) }
        if listing.choiceSource == "request" { return (nil, nil) }
        return (listing.chosenServers, listing.chosenTools)
    }

    /// The choice a listing starts from: the preset's stored list, or the daemon's default when
    /// the list is unset. Starting the choice makes that start its baseline, so an untouched list
    /// sends no change.
    private func makeClaudeSelection(_ listing: ClaudeToolListing) -> ClaudeToolSelection {
        let daemon = daemonClaudeLists(listing)
        return ClaudeToolSelection(
            listing: listing, servers: storedServers ?? daemon.servers, tools: storedTools ?? daemon.tools)
    }

    /// Whether the checklist holds a change the operator has staged and not kept.
    private var hasStagedClaudeTools: Bool {
        guard let selection = claudeSelection else { return false }
        return selection.serversToSend != nil || selection.toolsToSend != nil
    }

    /// A fresh daemon default re-bases a checklist that holds no staged change, so a reopened
    /// checklist starts from the current default. A set side keeps the preset's stored list and a
    /// staged change is kept as it is.
    private func rebaseClaudeSelection() {
        guard let listing = claudeSelection?.listing, !hasStagedClaudeTools else { return }
        claudeSelection = makeClaudeSelection(listing)
    }

    // MARK: - Fields with three states

    public var contextFiles: ContextFiles {
        get { draft.hasContextFiles ? (draft.contextFiles ? .on : .off) : .unset }
        set {
            switch newValue {
            case .unset: draft.clearContextFiles()
            case .on: draft.contextFiles = true
            case .off: draft.contextFiles = false
            }
        }
    }

    /// The chosen key of each provider, empty where the preset does not choose.
    public func key(for provider: String) -> String { draft.providerKeys.keys[provider] ?? "" }

    public func setKey(_ name: String, for provider: String) {
        if name.isEmpty {
            draft.providerKeys.keys[provider] = nil
            if draft.providerKeys.keys.isEmpty { draft.clearProviderKeys() }
        } else {
            draft.providerKeys.keys[provider] = name
        }
    }

    /// Every provider with a key, or with one that this preset names.
    public var keyProviders: [String] {
        Set(keyNames.keys).union(draft.providerKeys.keys.keys).sorted()
    }

    public func addLabel() { labels.append(Label(key: "", value: "")) }
    public func addPin() { pins.append(Pin(isMemory: false, content: "", why: "")) }
    public func removeLabel(_ id: UUID) { labels.removeAll { $0.id == id } }
    public func removePin(_ id: UUID) { pins.removeAll { $0.id == id } }

    // MARK: - Saving

    private static func clean(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Nil for text that is not a whole number from 0.
    private static func count(_ text: String) -> Int32? {
        Int32(clean(text)).flatMap { $0 >= 0 ? $0 : nil }
    }

    /// Why the preset cannot be saved, or nil when it can.
    public var problem: String? {
        if let problem = PresetNames.problem(Self.clean(draft.name)) { return problem }
        if !Self.clean(budget).isEmpty, (SpawnForm.parsedBudget(budget) ?? -1) < 0 {
            return "The budget is a number in USD. 0 is no limit."
        }
        for (text, title) in [(maxChildren, "subagent limit"), (maxDepth, "subagent depth")]
        where !Self.clean(text).isEmpty && Self.count(text) == nil {
            return "The \(title) is a whole number. 0 allows none."
        }
        for (list, title) in shownLists where list.mode == .only && list.names.isEmpty {
            return "Choose some \(title), or choose None."
        }
        let keys = labels.map { Self.clean($0.key) }
        if keys.contains("") { return "Every label needs a name." }
        if Set(keys).count != keys.count { return "Two labels have the same name." }
        if pins.contains(where: { Self.clean($0.content).isEmpty || Self.clean($0.why).isEmpty }) {
            return "Every pin needs its text or memory path, and a reason."
        }
        return nil
    }

    private var shownLists: [(PresetList, String)] {
        var lists = [(secrets, "secrets")]
        if isFundi { lists += [(tools, "tools"), (skills, "skills")] }
        if hasModel { lists.append((mcpServers, "MCP servers")) }
        return lists
    }

    public var hasChanges: Bool { row != opened }

    /// The preset to save, without what its kind does not take.
    var row: Rafiki_V1_PresetRow {
        var row = draft
        row.name = Self.clean(draft.name)
        row.description_p = Self.clean(draft.description_p)
        row.executor = Self.clean(draft.executor)
        row.provider = Self.clean(draft.provider)
        if budget != (opened.hasMaxCost ? SpawnForm.number(opened.maxCost) : "") {
            if let cost = SpawnForm.parsedBudget(budget) { row.maxCost = cost } else { row.clearMaxCost() }
        }
        if let count = Self.count(maxChildren) { row.maxChildren = count } else { row.clearMaxChildren() }
        if let depth = Self.count(maxDepth) { row.maxDepth = depth } else { row.clearMaxDepth() }
        if let list = tools.list { row.tools = list } else { row.clearTools() }
        if let list = skills.list { row.skills = list } else { row.clearSkills() }
        if let list = mcpServers.list { row.mcpServers = list } else { row.clearMcpServers() }
        if let list = secrets.list { row.secrets = list } else { row.clearSecrets() }
        row.labels = Dictionary(
            labels.map { (Self.clean($0.key), $0.value) }, uniquingKeysWith: { _, last in last })
        row.pins = pins.map { pin in
            .with {
                if pin.isMemory { $0.memoryPath = Self.clean(pin.content) } else { $0.text = pin.content }
                $0.why = Self.clean(pin.why)
            }
        }
        if !isFundi {
            row.thinking = ""
            row.systemPrompt = ""
            row.clearTools()
            row.clearSkills()
            row.clearContextFiles()
        }
        if kind != "claude" {
            row.workspaceTools = ""
            row.clearClaudeMcpServers()
            row.clearClaudeTools()
        }
        if !hasModel {
            row.model = ""
            row.provider = ""
            row.clearMcpServers()
        }
        return row
    }

    public func save() async {
        guard !isSaving, saved == nil, problem == nil else { return }
        isSaving = true
        error = nil
        defer { isSaving = false }
        let row = row
        let client = client
        do {
            let current = try await PresetCalls.current(client, name: row.name)
            if isNew, current != nil {
                error = "There is already a preset named \(row.name)."
                return
            }
            if let original, current?.version != original.version {
                error =
                    current == nil
                    ? "This preset was deleted. Copy it to keep your changes."
                    : "This preset was changed somewhere else. Close it and open it again."
                return
            }
            saved = try await PresetCalls.put(client, row)
        } catch {
            self.error = PresetCalls.text(error)
        }
    }
}

extension PresetForm {
    public var claudeReady: Bool { true }
    public var claudeLoadError: String? { nil }
    public var claudeListingTarget: ClaudeToolTarget? {
        guard showsClaudeToolsRow, !Self.clean(cwd).isEmpty else { return nil }
        return .planned(plannedSpawn())
    }
    public var claudeListingProblem: String? {
        guard showsClaudeToolsRow, Self.clean(cwd).isEmpty else { return nil }
        return "Enter the working directory first."
    }
    public var claudeBusy: Bool { isSaving }
    public var claudeCanConfirm: Bool { !isSaving }
    public var claudeBlocksDismissal: Bool { isSaving || workingClaudeToolsChanged }

    /// Whether the checklist holds a change the operator has not kept or discarded.
    private var workingClaudeToolsChanged: Bool { hasStagedClaudeTools }
    public var claudeConfirmTitle: String { "Done" }
    public var claudeResetTitle: String? { "Use default" }
    public var claudeWarnings: [String] { [] }
    public var claudeError: String? { nil }
    public var showsClaudeToolsStatus: Bool { false }

    public func claudeRestartNotice(isExited: Bool) -> String? { nil }

    public func prepareClaudeTools() async {}

    public func adoptClaudeListing(_ listing: ClaudeToolListing) {
        guard showsClaudeToolsRow else { return }
        if claudeChoice == nil, listing.choiceSource != "request" {
            claudeChoice = ClaudeToolChoice(
                servers: listing.chosenServers, tools: listing.chosenTools,
                source: listing.choiceSource, machine: listing.machine)
        }
        if hasStagedClaudeTools {
            claudeSelection?.updateListing(listing)
        } else {
            claudeSelection = makeClaudeSelection(listing)
        }
    }

    public func discardClaudeTools() {
        guard let listing = claudeSelection?.listing else { return }
        claudeSelection = makeClaudeSelection(listing)
    }

    /// "Use default" makes both lists unset.
    public func resetClaudeTools() {
        draft.clearClaudeMcpServers()
        draft.clearClaudeTools()
        guard let listing = claudeSelection?.listing else { return }
        claudeSelection = makeClaudeSelection(listing)
    }

    /// Stores a list only when the operator changed it in the checklist: an untouched list stays
    /// what it was, an unset list stays unset, and a stored list keeps its names byte for byte.
    public func confirmClaudeTools() async -> Bool {
        guard let selection = claudeSelection else { return true }
        let servers = selection.serversToSend
        let tools = selection.toolsToSend
        if let servers { draft.claudeMcpServers = .with { $0.items = servers } }
        if let tools { draft.claudeTools = .with { $0.items = tools } }
        if servers != nil || tools != nil {
            claudeSelection = makeClaudeSelection(selection.listing)
        }
        return true
    }
}

/// The presets of one server, for the list that manages them.
@MainActor @Observable
public final class PresetLibrary {
    public private(set) var rows: [Rafiki_V1_PresetRow] = []
    public private(set) var isLoaded = false
    public private(set) var error: String?
    public var client: RafikiClient {
        didSet { if client !== oldValue { Task { await load() } } }
    }

    public init(client: RafikiClient) { self.client = client }

    public func load() async {
        do {
            rows = try await PresetCalls.list(client)
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = PresetCalls.text(error)
        }
        isLoaded = true
    }

    public func delete(_ name: String) async {
        do {
            try await PresetCalls.delete(client, name: name)
            await load()
        } catch {
            self.error = PresetCalls.text(error)
        }
    }
}

/// The unary calls, kept out of the main actor so their request closures are not isolated to it.
enum PresetCalls {
    static func text(_ error: any Error) -> String {
        if let rafiki = error as? RafikiError, !rafiki.message.isEmpty { return rafiki.message }
        return error.localizedDescription
    }

    static func list(_ client: RafikiClient) async throws -> [Rafiki_V1_PresetRow] {
        let response: Rafiki_V1_ListPresetsResponse = try await client.call { control in
            await control.listPresets(request: .init())
        }
        return response.rows
    }

    /// The live preset with this name, or nil.
    static func current(_ client: RafikiClient, name: String) async throws -> Rafiki_V1_PresetRow? {
        do {
            let response: Rafiki_V1_GetPresetResponse = try await client.call { control in
                await control.getPreset(request: .with { $0.name = name })
            }
            return response.rows.first
        } catch let error as RafikiError where error.kind == .other(.notFound) {
            return nil
        }
    }

    static func put(
        _ client: RafikiClient, _ row: Rafiki_V1_PresetRow
    ) async throws -> Rafiki_V1_PresetRow {
        let response: Rafiki_V1_PutPresetResponse = try await client.call { control in
            await control.putPreset(request: .with { $0.preset = row })
        }
        return response.preset
    }

    static func delete(_ client: RafikiClient, name: String) async throws {
        let _: Rafiki_V1_DeletePresetResponse = try await client.call { control in
            await control.deletePreset(request: .with { $0.name = name })
        }
    }

    // The lists below only offer names to pick. Without one the operator types them.

    static func skills(_ client: RafikiClient) async -> [String] {
        let response: Rafiki_V1_ListSkillsResponse? = try? await client.call { control in
            await control.listSkills(request: .init())
        }
        return (response?.rows ?? []).filter { !$0.shadowed }.map { "\($0.namespace):\($0.name)" }.sorted()
    }

    static func tools(_ client: RafikiClient) async -> [Rafiki_V1_BuiltinTool] {
        let response: Rafiki_V1_ListBuiltinToolsResponse? = try? await client.call { control in
            await control.listBuiltinTools(request: .init())
        }
        return response?.tools ?? []
    }

    static func servers(_ client: RafikiClient) async -> [String] {
        let response: Rafiki_V1_ListMcpDefinitionsResponse? = try? await client.call { control in
            await control.listMcpDefinitions(request: .init())
        }
        let names = (response?.rows ?? []).map(\.definition.name) + (response?.central ?? []).map(\.name)
        return Set(names).sorted()
    }

    static func secrets(_ client: RafikiClient) async -> [String] {
        let response: Rafiki_V1_ListSecretDefinitionsResponse? = try? await client.call { control in
            await control.listSecretDefinitions(request: .init())
        }
        return (response?.rows ?? []).map(\.name).sorted()
    }

    static func keys(_ client: RafikiClient) async -> [String: [String]] {
        let response: Rafiki_V1_ListProviderKeysResponse? = try? await client.call { control in
            await control.listProviderKeys(request: .init())
        }
        return Dictionary(grouping: response?.rows ?? [], by: \.provider)
            .mapValues { $0.map(\.name).sorted() }
    }
}
