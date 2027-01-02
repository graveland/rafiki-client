import Foundation
import Observation
import RafikiSDK

/// The edit form of one agent: its name, model, budget and settings.
///
/// It opens on what the daemon holds and sends only what changed. The daemon takes the fields in
/// several calls, so a save can stop halfway: what was taken counts as saved, the rest stays typed,
/// and a second save sends only that. The model goes last, because it can put another agent in the
/// place of this one, which then takes everything saved before.
@MainActor @Observable
public final class AgentEditForm: Identifiable, ModelChoosing {
    /// Everything the operator can change.
    struct Values: Equatable {
        var name = ""
        var model = ""
        var maxCost: Double?
        var maxChildren: Int32?
        /// Nil for an agent whose executors come from a selector.
        var allExecutors: Bool?
        var executors: Set<String> = []
        var secrets: [String] = []
        var onlyResults = false
        var contextWarning = "default"
        var providerKeys: [String: String] = [:]
        /// Claude Code's own MCP servers: nil when the daemon did not say (all), empty when none.
        var claudeServers: [String]?
        /// Claude Code's own built-in tools: nil when the daemon did not say (all), empty when none.
        var claudeTools: [String]?
    }

    public struct Executor: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        /// The machine the executor runs on, or its id when it names none.
        public let machine: String
    }

    public let id: String
    public let title: String
    /// Whether another agent spawned it, which its turns can wake.
    public let hasParent: Bool
    /// Replaced when a new session opens: the old client is shut down.
    public var client: RafikiClient

    public var name = ""
    public var model = ""
    public var modelQuery: ModelQuery {
        didSet { modelQuery.save(in: defaults) }
    }
    /// USD in the operator's number format. Empty is no limit.
    public var budget = ""
    public var maxChildren = ""
    public var allExecutors = false {
        didSet { if allExecutors != oldValue { executorsTouched = true } }
    }
    public private(set) var chosenExecutors: Set<String> = []
    /// The names and patterns of the secrets the agent may use. None is an empty list.
    public var secrets = PresetList(.init())
    public var onlyResults = false
    public var contextWarning = "default"
    public var providerKeys: [String: String] = [:]
    /// Claude Code's own MCP servers the agent holds: nil when the daemon did not say (all),
    /// empty when none.
    public private(set) var claudeServers: [String]?
    /// Claude Code's own built-in tools the agent holds: nil when the daemon did not say (all),
    /// empty when none.
    public private(set) var claudeTools: [String]?
    /// Claude Code's own tools being edited, once a listing arrived. Nil for another kind and
    /// before a listing.
    public var claudeSelection: ClaudeToolSelection?
    /// The agent's rafiki tools, MCP servers and skills being edited, once a listing arrived. Nil
    /// for another kind and before a listing.
    public var agentSelection: AgentToolSelection?
    /// What to add to the routing, such as `prefer=fireworks`.
    public var routingChange = ""

    public private(set) var kind = ""
    public private(set) var models: [Rafiki_V1_ModelRow] = []
    public private(set) var loadError: String?
    public private(set) var routing = ""
    public private(set) var spent: Double?
    public private(set) var executors: [Executor] = []
    /// The names of the operator's keys, for each provider with one.
    public private(set) var keyNames: [String: [String]] = [:]
    /// The names of the operator's secrets. Empty when the server did not say.
    public private(set) var secretNames: [String] = []
    public private(set) var isLoaded = false
    public private(set) var isSaving = false
    public private(set) var isDone = false
    public private(set) var error: String?
    /// The agent that took this one's place, after a change of model that needed one.
    public private(set) var replacement: String?
    /// What the operator must know about a finished save.
    public private(set) var notices: [String] = []
    /// Warnings the server sent with a stored change, kept until the form is dismissed.
    public private(set) var warnings: [String] = []

    /// Whether the server sent a warning that the operator must read before the form closes.
    public var hasWarnings: Bool { !warnings.isEmpty }

    /// Whether the sheet must not be dismissed by a swipe or Escape: while saving, with unsaved
    /// changes, or after a finished save, which closes through its own button so the edit
    /// finishes.
    public var blocksDismissal: Bool { isSaving || hasChanges || isDone }

    /// The title of the toolbar button that closes the form: a finished save with nothing typed
    /// since has stored its changes, so leaving is done, not cancelled.
    public var closeTitle: String { isDone && !hasChanges ? "Done" : "Cancel" }

    /// Whether the checklist's status inset shows the warnings and the error of a stored change.
    /// A form whose agent did not load draws its error in the checklist's placeholder instead.
    public var showsClaudeToolsStatus: Bool { isLoaded && (hasWarnings || error != nil) }

    /// Whether the tools checklist's status inset shows the warnings and the error of a stored
    /// change.
    public var showsAgentToolsStatus: Bool { isLoaded && (hasWarnings || error != nil) }

    private var child = Rafiki_V1_ChildSummary()
    @ObservationIgnored private let defaults: UserDefaults
    private var stored = Values()
    private var executorsTouched = false

    public init(agent: Agent, client: RafikiClient, defaults: UserDefaults) {
        self.defaults = defaults
        self.modelQuery = .saved(in: defaults)
        self.id = agent.id
        self.title = agent.title
        self.hasParent = agent.parentID != nil
        self.client = client
        self.name = agent.name
    }

    // MARK: - Loading

    public func load() async {
        guard !isLoaded else { return }
        error = nil
        let client = client
        let id = id
        async let machines = try? AgentEditCalls.executors(client)
        async let keys = try? AgentEditCalls.providerKeys(client)
        async let secrets = PresetCalls.secrets(client)
        async let fundi = AgentModels.list(client, kind: "fundi")
        do {
            let child = try await AgentModels.child(client, id: id)
            install(child, machines: await machines ?? [], keys: await keys ?? [])
            secretNames = await secrets
            var listed = await fundi
            if child.kind == "claude" {
                let known = Set(listed.rows.map(\.id))
                listed.rows += await AgentModels.list(client, kind: "claude").rows.filter {
                    !known.contains($0.id) && AgentFork.restartID($0.id) != nil
                }
            }
            models = listed.rows
            loadError = listed.error
        } catch is CancellationError {
        } catch {
            self.error = Self.text(error)
        }
    }

    /// Reads the agent the tools are chosen for, once. The listing itself is asked by the
    /// checklist when it opens.
    public func prepareAgentTools() async {
        await load()
    }

    private func install(
        _ child: Rafiki_V1_ChildSummary, machines: [Rafiki_V1_ExecutorRow],
        keys: [Rafiki_V1_ProviderKeyRow]
    ) {
        self.child = child
        kind = child.kind
        routing = child.routing
        spent = child.hasCostUsd ? child.costUsd : nil
        var values = Values()
        values.name = child.name
        values.model = child.model
        values.maxCost = child.hasMaxCost && child.maxCost > 0 ? child.maxCost : nil
        values.maxChildren = child.hasMaxChildren ? child.maxChildren : nil
        if child.hasExecutorSet {
            values.allExecutors = child.executorSet.items == ["all"]
            values.executors = values.allExecutors == true ? [] : Set(child.executorSet.items)
        }
        values.secrets = child.secretSet
        values.onlyResults = child.notify == "result"
        values.contextWarning = child.contextWarning.isEmpty ? "default" : child.contextWarning
        values.providerKeys = child.hasProviderKeys ? child.providerKeys.keys : [:]
        values.claudeServers = child.hasClaudeMcpServers ? child.claudeMcpServers.items : nil
        values.claudeTools = child.hasClaudeTools ? child.claudeTools.items : nil
        stored = values

        name = values.name
        model = values.model
        budget = values.maxCost.map(SpawnForm.number) ?? ""
        maxChildren = values.maxChildren.map { String($0) } ?? ""
        allExecutors = values.allExecutors ?? false
        chosenExecutors = values.executors
        secrets = PresetList(.with { $0.items = values.secrets })
        onlyResults = values.onlyResults
        contextWarning = values.contextWarning
        providerKeys = values.providerKeys
        claudeServers = values.claudeServers
        claudeTools = values.claudeTools
        claudeSelection = nil
        agentSelection = nil
        executorsTouched = false
        warnings = []

        let known = machines.map {
            let machine = $0.machine.trimmingCharacters(in: .whitespacesAndNewlines)
            return Executor(
                id: $0.id, title: SpawnForm.executorTitle($0),
                machine: machine.isEmpty ? $0.id : machine)
        }
        let missing = values.executors.subtracting(known.map(\.id)).sorted()
        executors = known + missing.map { Executor(id: $0, title: $0, machine: $0) }
        keyNames = Dictionary(grouping: keys, by: \.provider).mapValues { $0.map(\.name).sorted() }
        isLoaded = true
    }

    // MARK: - Model

    public var recentModels: [Rafiki_V1_ModelRow] { [] }
    public var emptyModelTitle: String? { nil }
    /// A script runs no model.
    public var hasModel: Bool { kind != "script" }

    public var modelTitle: String {
        models.first { $0.id == model }.map(ModelFacts.title) ?? model
    }

    /// What the chosen model does to the agent, or nil when it stays.
    public var modelChange: String? {
        guard isLoaded, model != stored.model else { return nil }
        if AgentFork.route(source: child, to: model) != .fork {
            return "The agent restarts on this model and keeps its conversation. A turn in progress is lost."
        }
        let text =
            "The conversation goes on in a new fundi agent, which takes this one's name, settings, "
            + "subagents and schedules. This one is closed, and a turn in progress is lost."
        return kind == "claude"
            ? text + " The new agent does not use the Claude subscription." : text
    }

    // MARK: - Editing

    public var contextWarningChoices: [String] {
        let plain = ["default"] + (3...9).map { "0.\($0)" }
        return plain.contains(stored.contextWarning) ? plain : plain + [stored.contextWarning]
    }

    public static func contextWarningTitle(_ level: String) -> String {
        guard let fraction = Double(level) else { return "Automatic" }
        return "At \(Int((fraction * 100).rounded()))% of the window"
    }

    /// Whether the agent's executors come from an old selector and were not chosen here.
    public var usesSelector: Bool { stored.allExecutors == nil && !executorsTouched }

    /// Whether the daemon routes this agent's requests, which only its own kind has.
    public var hasRouting: Bool { kind == "fundi" }

    /// Whether the agent runs Claude Code, which has its own tool selection.
    public var isClaude: Bool { kind == "claude" }

    /// Whether the agent is a fundi agent, which chooses its built-in tools and skills too.
    public var isFundi: Bool { kind == "fundi" }

    /// Whether the agent has rafiki tools to choose: a fundi agent's tools, MCP servers and
    /// skills, or a claude agent's rafiki MCP servers.
    public var hasAgentTools: Bool { isFundi || isClaude }

    /// What the tools row shows: what the agent holds in one line as the last listing named it,
    /// or "Choose" before a listing arrived.
    public var agentToolsSummary: String { agentSelection?.summary ?? "Choose" }

    /// Whether the form changes the agent's rafiki tools, MCP servers or skills.
    public var changesAgentTools: Bool {
        agentSelection?.serversToSend != nil
            || agentSelection?.toolsToSend != nil
            || agentSelection?.skillsToSend != nil
    }

    /// Whether the tools checklist has a change to store: the form read the agent, the choice
    /// differs from what the agent holds, and no save is in flight.
    public var agentToolsCanConfirm: Bool { isLoaded && changesAgentTools && !isSaving }

    /// Whether the tools checklist must not be dismissed by a swipe or Escape: while saving, or
    /// with a tool change that is not stored.
    public var agentToolsBlocksDismissal: Bool { isSaving || changesAgentTools }

    /// The chosen tools and skills in one line with the estimated size they take, such as
    /// "2 of 3 tools chosen, 1 of 2 skills chosen, ~1.2k tokens estimated". Empty before a
    /// listing.
    public var agentToolsFooterSummary: String {
        guard let selection = agentSelection else { return "" }
        var parts = [
            "\(Self.countText(selection.chosenCount, selection.totalCount, noun: "tool")) chosen"
        ]
        if selection.skillCount > 0 {
            let skills = Self.countText(
                selection.chosenSkillCount, selection.skillCount, noun: "skill")
            parts.append("\(skills) chosen")
        }
        parts.append("\(selection.chosenSizeText) tokens estimated")
        return parts.joined(separator: ", ")
    }

    /// How many of a group's entries are chosen, such as "2 of 3 tools".
    private static func countText(_ chosen: Int, _ total: Int, noun: String) -> String {
        "\(chosen) of \(total) \(noun)\(total == 1 ? "" : "s")"
    }

    /// The line a save must say first: a fundi agent's tools apply when the turn ends, a claude
    /// agent's rafiki servers restart it, and an exited agent says nothing. Nil when nothing
    /// changed.
    public func agentToolsNotice(isExited: Bool) -> String? {
        guard !isExited, changesAgentTools else { return nil }
        return isClaude ? Self.claudeRestartNotice : Self.agentToolsApplyNotice
    }

    /// What a save that changes a fundi agent's tools says first while it has not exited.
    public static let agentToolsApplyNotice =
        "Applies when this turn ends. Removed tools use context until the next compaction."

    /// Builds the rafiki tools selection from a listing the daemon answered and the lists the
    /// agent holds. A form of another kind has none.
    public func installAgentListing(_ listing: AgentToolListing) {
        guard hasAgentTools else { return }
        agentSelection = AgentToolSelection(listing: listing, kind: isClaude ? .claude : .fundi)
    }

    /// Installs a listing once, then keeps the choice across a newer listing.
    public func adoptAgentListing(_ listing: AgentToolListing) {
        guard hasAgentTools else { return }
        if agentSelection == nil {
            installAgentListing(listing)
        } else {
            agentSelection?.updateListing(listing)
        }
    }

    /// Drops a staged choice of the agent's tools: the selection goes back to what the agent
    /// holds.
    public func discardAgentTools() {
        agentSelection?.reset()
    }

    /// What the Claude tools row shows for a claude agent, such as "claude_docs, linear (4 tools)"
    /// or "all".
    public var claudeToolsSummary: String {
        ClaudeToolSelection.summary(servers: claudeServers, tools: claudeTools)
    }

    /// Whether the form changes Claude Code's own servers or built-in tools.
    public var changesClaudeTools: Bool {
        claudeSelection?.serversToSend != nil || claudeSelection?.toolsToSend != nil
    }

    /// The machine a listing of Claude's own tools is asked of, from the agent's stored executor
    /// set and the machines the server lists. "the machine" when neither names one.
    public var claudeMachine: String {
        let set: [String]? = stored.allExecutors.map { $0 ? ["all"] : stored.executors.sorted() }
        var names: [String: String] = [:]
        for executor in executors { names[executor.id] = executor.machine }
        return ClaudeToolMachine.label(executors: set, names: names)
    }

    /// The line a save must say first: a change to a claude agent's own tools restarts it when
    /// its turn ends, unless it has exited. Nil when no line is needed.
    public func claudeRestartNotice(isExited: Bool) -> String? {
        guard !isExited, changesClaudeTools else { return nil }
        return Self.claudeRestartNotice
    }

    /// What a save that changes a claude agent's own tools says first while it has not exited.
    public static let claudeRestartNotice =
        "Claude restarts when this turn ends and reads the conversation again at full price."

    /// Builds the Claude tools selection from a listing the machine answered and the lists the
    /// agent holds. A form of another kind has none.
    public func installClaudeListing(_ listing: ClaudeToolListing) {
        guard kind == "claude" else { return }
        claudeSelection = ClaudeToolSelection(
            listing: listing, servers: stored.claudeServers, tools: stored.claudeTools)
    }

    /// Drops a staged choice of Claude's own tools: the selection goes back to what the agent
    /// holds.
    public func discardClaudeTools() {
        claudeSelection?.reset()
    }

    public func setExecutor(_ id: String, chosen: Bool) {
        executorsTouched = true
        if chosen { chosenExecutors.insert(id) } else { chosenExecutors.remove(id) }
    }

    /// Why the form cannot be saved, or nil when it can.
    public var problem: String? {
        guard isLoaded else { return nil }
        if cleanName.isEmpty, !stored.name.isEmpty { return "Enter a name." }
        if model != stored.model, AgentFork.route(source: child, to: model) == .fork,
            let refusal = AgentFork.refusal(child)
        {
            return refusal
        }
        if let problem = SpawnForm.budgetProblem(budget) { return problem }
        if !maxChildren.trimmingCharacters(in: .whitespaces).isEmpty, typedChildren == nil {
            return "The subagent limit is a whole number. 0 allows none."
        }
        if executorsTouched, !allExecutors, chosenExecutors.isEmpty {
            return "Choose at least one executor."
        }
        return nil
    }

    public var hasChanges: Bool {
        isLoaded
            && (nameChange != nil || costChange != nil || childrenChange != nil
                || settingsRequest() != nil || !cleanRouting.isEmpty || model != stored.model)
    }

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var cleanRouting: String {
        hasRouting ? routingChange.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }
    private var typedChildren: Int32? {
        Int32(maxChildren.trimmingCharacters(in: .whitespaces)).flatMap { $0 >= 0 ? $0 : nil }
    }
    /// What the secrets row shows.
    public var secretsSummary: String { secrets.names.isEmpty ? "None" : secrets.summary }

    private var nameChange: String? { cleanName == stored.name ? nil : cleanName }
    /// The daemon's 0 is "no limit".
    private var costChange: Double? {
        // Compared as text too: the field rounds what it shows.
        guard budget != (stored.maxCost.map(SpawnForm.number) ?? "") else { return nil }
        let typed = SpawnForm.parsedBudget(budget)
        return typed == stored.maxCost ? nil : typed ?? 0
    }
    private var childrenChange: Int32? {
        typedChildren.flatMap { $0 == stored.maxChildren ? nil : $0 }
    }

    private func settingsRequest() -> Rafiki_V1_SetSettingsRequest? {
        var request = Rafiki_V1_SetSettingsRequest()
        if executorsTouched,
            stored.allExecutors != allExecutors
                || (!allExecutors && stored.executors != chosenExecutors)
        {
            request.executors.items = allExecutors ? ["all"] : chosenExecutors.sorted()
        }
        if Set(secrets.names) != Set(stored.secrets) {
            request.secrets = .with { $0.items = secrets.names }
        }
        if onlyResults != stored.onlyResults { request.notify = onlyResults ? "result" : "all" }
        if contextWarning != stored.contextWarning { request.contextWarning = contextWarning }
        let keys = providerKeys.filter { !$0.value.isEmpty && stored.providerKeys[$0.key] != $0.value }
        if !keys.isEmpty { request.providerKeys.keys = keys }
        if let servers = claudeSelection?.serversToSend {
            request.claudeMcpServers.items = servers
        }
        if let tools = claudeSelection?.toolsToSend {
            request.claudeTools.items = tools
        }
        if let servers = agentSelection?.serversToSend {
            request.mcpServers.items = servers
        }
        if let tools = agentSelection?.toolsToSend {
            request.tools.items = tools
        }
        if let skills = agentSelection?.skillsToSend {
            request.skills.items = skills
        }
        guard request != Rafiki_V1_SetSettingsRequest() else { return nil }
        request.childID = id
        return request
    }

    // MARK: - Saving

    /// Sends only the claude_mcp_servers and claude_tools lists that changed, and takes them as
    /// what the agent holds. Returns true when the server took them, or when nothing changed.
    public func saveClaudeTools() async -> Bool {
        guard isLoaded, !isSaving, let selection = claudeSelection else { return false }
        let servers = selection.serversToSend
        let tools = selection.toolsToSend
        guard servers != nil || tools != nil else { return true }
        isSaving = true
        error = nil
        defer { isSaving = false }
        var request = Rafiki_V1_SetSettingsRequest()
        request.childID = id
        if let servers { request.claudeMcpServers.items = servers }
        if let tools { request.claudeTools.items = tools }
        do {
            recordWarnings(try await AgentEditCalls.settings(client, request))
            if request.hasClaudeMcpServers {
                stored.claudeServers = request.claudeMcpServers.items
                claudeServers = stored.claudeServers
            }
            if request.hasClaudeTools {
                stored.claudeTools = request.claudeTools.items
                claudeTools = stored.claudeTools
            }
            claudeSelection?.markSaved(servers: servers, tools: tools)
            return true
        } catch {
            self.error = Self.text(error)
            return false
        }
    }

    /// Sends only the rafiki tools, MCP servers and skills lists that changed, and takes them as
    /// what the agent holds. Returns true when the server took them, or when nothing changed.
    public func saveAgentTools() async -> Bool {
        guard isLoaded, !isSaving, let selection = agentSelection else { return false }
        let servers = selection.serversToSend
        let tools = selection.toolsToSend
        let skills = selection.skillsToSend
        guard servers != nil || tools != nil || skills != nil else { return true }
        isSaving = true
        error = nil
        defer { isSaving = false }
        var request = Rafiki_V1_SetSettingsRequest()
        request.childID = id
        if let servers { request.mcpServers.items = servers }
        if let tools { request.tools.items = tools }
        if let skills { request.skills.items = skills }
        do {
            recordWarnings(try await AgentEditCalls.settings(client, request))
            agentSelection?.markSaved(servers: servers, tools: tools, skills: skills)
            return true
        } catch {
            self.error = Self.text(error)
            return false
        }
    }

    public func save() async {
        guard isLoaded, !isSaving, problem == nil else { return }
        isSaving = true
        error = nil
        defer { isSaving = false }
        let client = client
        do {
            if let change = nameChange {
                try await AgentEditCalls.rename(client, id: id, name: change)
                stored.name = change
            }
            if costChange != nil || childrenChange != nil {
                let cost = costChange
                let children = childrenChange
                try await AgentEditCalls.budget(client, id: id, cost: cost, children: children)
                if let cost { stored.maxCost = cost > 0 ? cost : nil }
                if let children { stored.maxChildren = children }
            }
            if let request = settingsRequest() {
                recordWarnings(try await AgentEditCalls.settings(client, request))
                if request.hasExecutors {
                    stored.allExecutors = request.executors.items == ["all"]
                    stored.executors = stored.allExecutors == true ? [] : Set(request.executors.items)
                    executorsTouched = false
                }
                if request.hasSecrets { stored.secrets = request.secrets.items }
                if request.hasNotify { stored.onlyResults = request.notify == "result" }
                if request.hasContextWarning { stored.contextWarning = request.contextWarning }
                if request.hasProviderKeys {
                    stored.providerKeys.merge(request.providerKeys.keys) { _, new in new }
                }
                if request.hasClaudeMcpServers {
                    stored.claudeServers = request.claudeMcpServers.items
                    claudeServers = stored.claudeServers
                }
                if request.hasClaudeTools {
                    stored.claudeTools = request.claudeTools.items
                    claudeTools = stored.claudeTools
                }
                claudeSelection?.markSaved(
                    servers: request.hasClaudeMcpServers ? request.claudeMcpServers.items : nil,
                    tools: request.hasClaudeTools ? request.claudeTools.items : nil)
                agentSelection?.markSaved(
                    servers: request.hasMcpServers ? request.mcpServers.items : nil,
                    tools: request.hasTools ? request.tools.items : nil,
                    skills: request.hasSkills ? request.skills.items : nil)
            }
            if !cleanRouting.isEmpty {
                routing = try await AgentEditCalls.routing(client, id: id, delta: cleanRouting)
                routingChange = ""
            }
            if model != stored.model { try await changeModel(client) }
            isDone = true
        } catch {
            self.error = Self.text(error)
        }
    }

    private func changeModel(_ client: RafikiClient) async throws {
        let current = try await AgentModels.child(client, id: id)
        switch AgentFork.route(source: current, to: model) {
        case .restart(let target):
            try await AgentModels.command(client, id: id, "/model \(target)")
        case .fork:
            let row = models.first { $0.id == model }
            let spawned = try await AgentFork.spawn(
                client, source: current, model: model,
                window: row.flatMap { $0.hasContextWindow ? $0.contextWindow : nil }, name: "",
                replaces: true)
            notices = spawned.warnings
            notices += await AgentFork.replace(client, source: current, with: spawned.childID)
            replacement = spawned.childID
            // A warning about this agent does not hold for the one that replaced it.
            warnings = []
        }
        stored.model = model
    }

    private static func text(_ error: any Error) -> String {
        if let rafiki = error as? RafikiError, !rafiki.message.isEmpty { return rafiki.message }
        return error.localizedDescription
    }

    /// Keeps the warnings of a stored change, without repeating one the form already shows.
    private func recordWarnings(_ sent: [String]) {
        for warning in sent where !warnings.contains(warning) {
            warnings.append(warning)
        }
    }
}

extension AgentEditForm: ClaudeToolsChoosing {
    public var claudeReady: Bool { isLoaded }
    public var claudeLoadError: String? { error }
    public var claudeListingTarget: ClaudeToolTarget? { .child(id) }
    public var claudeListingProblem: String? { nil }
    public var claudeBusy: Bool { isSaving }
    public var claudeCanConfirm: Bool { isLoaded && changesClaudeTools && !isSaving }
    public var claudeBlocksDismissal: Bool { isSaving || changesClaudeTools }
    public var claudeConfirmTitle: String { "Save" }
    public var claudeResetTitle: String? { nil }
    public var claudeWarnings: [String] { warnings }
    public var claudeError: String? { error }

    public func prepareClaudeTools() async {
        await load()
    }

    public func adoptClaudeListing(_ listing: ClaudeToolListing) {
        guard kind == "claude" else { return }
        if claudeSelection == nil {
            claudeSelection = ClaudeToolSelection(
                listing: listing, servers: stored.claudeServers, tools: stored.claudeTools)
        } else {
            claudeSelection?.updateListing(listing)
        }
    }

    public func resetClaudeTools() {
        claudeSelection?.reset()
    }

    public func confirmClaudeTools() async -> Bool {
        await saveClaudeTools()
    }
}

/// The unary calls, kept out of the main actor so their request closures are not isolated to it.
private enum AgentEditCalls {
    static func executors(_ client: RafikiClient) async throws -> [Rafiki_V1_ExecutorRow] {
        let response: Rafiki_V1_ListExecutorsResponse = try await client.call { control in
            await control.listExecutors(request: .init())
        }
        return response.rows
    }

    static func providerKeys(_ client: RafikiClient) async throws -> [Rafiki_V1_ProviderKeyRow] {
        let response: Rafiki_V1_ListProviderKeysResponse = try await client.call { control in
            await control.listProviderKeys(request: .init())
        }
        return response.rows
    }

    static func rename(_ client: RafikiClient, id: String, name: String) async throws {
        _ = try await client.call { control in
            await control.rename(
                request: .with {
                    $0.childID = id
                    $0.name = name
                })
        }
    }

    static func budget(
        _ client: RafikiClient, id: String, cost: Double?, children: Int32?
    ) async throws {
        _ = try await client.call { control in
            await control.setBudget(
                request: .with {
                    $0.childID = id
                    if let cost { $0.maxCost = cost }
                    if let children { $0.maxChildren = children }
                })
        }
    }

    static func settings(
        _ client: RafikiClient, _ request: Rafiki_V1_SetSettingsRequest
    ) async throws -> [String] {
        let response: Rafiki_V1_SetSettingsResponse = try await client.call { control in
            await control.setSettings(request: request)
        }
        return response.warnings
    }

    static func routing(_ client: RafikiClient, id: String, delta: String) async throws -> String {
        let response: Rafiki_V1_SetRoutingResponse = try await client.call { control in
            await control.setRouting(
                request: .with {
                    $0.childID = id
                    $0.delta = delta
                })
        }
        return response.routing
    }
}
