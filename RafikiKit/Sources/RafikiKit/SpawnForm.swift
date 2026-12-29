import Foundation
import Observation
import RafikiSDK

private struct SpawnListError: Error {
    let message: String
}

/// The conversation that a new agent continues, and where in it.
public struct ForkSource: Hashable, Sendable {
    public let childID: String
    public let title: String
    /// The model that conversation ran on, as the server recorded it.
    public let model: String
    /// The message to start after, or empty for the last finished turn.
    public var cursor = ""

    public init(childID: String, title: String, model: String) {
        self.childID = childID
        self.title = title
        self.model = model
    }
}

/// The new-agent form's state and rules. The view only binds to it: what the
/// form sends, when it refuses, and what the lists mean live here.
@MainActor @Observable
public final class SpawnForm: ModelChoosing {
    /// The chosen preset's name, or nil for a direct spawn. A choice brings back where that
    /// preset was last used, and drops the model and budget that replaced the last one's.
    public var preset: String? {
        didSet {
            guard preset != oldValue else { return }
            model = ""
            budget = ""
            fillPlace()
            let before = Self.resolvedKind(preset: oldValue, kind: kind, presets: presets)
            let after = effectiveKind
            if after != before { reloadLists(for: after) }
            claudeValuesChanged()
        }
    }
    /// The direct spawn kind. Ignored while a preset with a kind is chosen.
    public var kind: String {
        didSet {
            guard kind != oldValue else { return }
            let before = Self.resolvedKind(preset: preset, kind: oldValue, presets: presets)
            let after = effectiveKind
            if after != before { reloadLists(for: after) }
            claudeValuesChanged()
        }
    }
    public var model: String = ""
    public var cwd: String = "" {
        didSet { if cwd != oldValue { claudeValuesChanged() } }
    }
    public var name: String = ""
    public var budget: String = ""
    public var prompt: String = ""
    /// The executor to pin, or nil to let the daemon choose.
    public var executorID: String? {
        didSet { if executorID != oldValue { claudeValuesChanged() } }
    }
    /// Claude Code's own tools being chosen, once a listing arrived.
    public var claudeSelection: ClaudeToolSelection?
    /// The daemon's answer for the planned spawn without a kept choice.
    public private(set) var claudeChoice: ClaudeToolChoice?
    /// Whether the server cannot answer what Claude's own tools would be.
    public private(set) var claudeNeedsNewerServer = false
    public private(set) var presets: [Rafiki_V1_PresetRow] = []
    public private(set) var models: [Rafiki_V1_ModelRow] = []
    public private(set) var executors: [Rafiki_V1_ExecutorRow] = []
    public private(set) var loadError: String?
    public private(set) var isSpawning: Bool = false
    public private(set) var isRetryingPrompt: Bool = false
    public private(set) var error: String?
    public private(set) var spawned: (childID: String, warnings: [String], promptError: String?)?
    public var client: RafikiClient {
        didSet { newPreset?.client = client }
    }
    /// The editor of a preset that starts as this form's choices.
    public var newPreset: PresetForm?
    /// The last directories used on this server, most recent first.
    public private(set) var recentDirectories: [String]
    /// What the model picker shows. Its filters and order are kept for the next form.
    public var modelQuery: ModelQuery {
        didSet { modelQuery.save(in: defaults) }
    }
    private var recentModelIDs: [String: [String]]
    /// Where the last agent of each preset was put. The empty name is "no preset".
    private var places: [String: Place]
    /// The place the form filled in, which another preset's place may replace.
    private var filled = Place()
    private var executorsLoaded = false

    /// A directory means something only on the machine that has it, so the two go together.
    private struct Place: Codable, Equatable {
        var cwd = ""
        var executorID: String?
    }

    /// What the last agent on a server was made from.
    private struct LastUsed: Codable {
        var preset: String?
        var kind: String
        var places: [String: Place]
    }

    /// The conversation the agent continues, or nil for one that starts empty.
    public let fork: ForkSource?
    /// What the forked agent was made from. Nil while it is read, and from a server that does not
    /// tell it of a closed agent.
    private var record: Rafiki_V1_ChildSummary?
    /// The model to choose once the list of models is there.
    private var wantedModel: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let server: UUID
    @ObservationIgnored private var listGeneration = 0
    @ObservationIgnored private var listTask: Task<Void, Never>?
    /// The two lists the operator kept from the checklist, as entries to send.
    private var claudeKept: ClaudeToolKept?
    /// The newest listing the checklist adopted, so a discarded choice goes back to the listing.
    private var claudeListing: ClaudeToolListing?
    @ObservationIgnored private var claudeChoiceGeneration = 0
    @ObservationIgnored private var claudeChoiceTask: Task<Void, Never>?

    /// The two lists an operator kept from the checklist, as entries to send.
    private struct ClaudeToolKept: Equatable {
        var servers: [String]
        var tools: [String]
    }

    /// `source` is the agent to fork when the server still has it, which tells where it worked.
    public init(
        client: RafikiClient, defaults: UserDefaults, server: UUID, fork: ForkSource? = nil,
        source: Agent? = nil
    ) {
        self.client = client
        self.fork = fork
        self.wantedModel = fork?.model
        self.defaults = defaults
        self.server = server
        let last = defaults.data(forKey: Self.lastUsedKey(server))
            .flatMap { try? JSONDecoder().decode(LastUsed.self, from: $0) }
        // The old conversation decides what a fork is, not the last new agent.
        self.preset = fork == nil ? last?.preset : nil
        self.kind = fork == nil ? last?.kind ?? "fundi" : "fundi"
        self.places = last?.places ?? [:]
        self.executorID = nil
        self.recentDirectories = Self.loadRecentDirectories(defaults: defaults, server: server)
        self.modelQuery = .saved(in: defaults)
        self.recentModelIDs =
            defaults.dictionary(forKey: Self.recentModelsKey(server)) as? [String: [String]] ?? [:]
        if let fork, fork.title != ConversationRow.unnamed {
            name = source == nil ? fork.title : "\(fork.title)-copy"
        }
        fillPlace()
        if let source, !source.cwd.isEmpty {
            cwd = source.cwd
            executorID = nil
        }
    }

    isolated deinit {
        listTask?.cancel()
        claudeChoiceTask?.cancel()
    }

    /// The kind the spawn will use: the preset's kind when it has one, else
    /// `fundi`; the direct kind when there is no preset.
    public var effectiveKind: String {
        // Only fundi can continue a conversation of another agent.
        fork != nil ? "fundi" : Self.resolvedKind(preset: preset, kind: kind, presets: presets)
    }

    /// The prompt holds text that has not been sent to the daemon: the form
    /// has not spawned, or the prompt send failed or is unconfirmed.
    public var hasUnsentPrompt: Bool {
        guard Self.clean(prompt) != nil else { return false }
        guard let spawned else { return true }
        return spawned.promptError != nil
    }

    /// Whether the sheet must not be dismissed by a swipe or Escape.
    public var blocksDismissal: Bool {
        isSpawning || isRetryingPrompt || hasUnsentPrompt
    }

    /// The new agent once there is nothing left to tell the user: no warning, and the prompt,
    /// if any, was sent.
    public var finishedChildID: String? {
        guard !isSpawning, !isRetryingPrompt, let spawned, spawned.warnings.isEmpty,
            spawned.promptError == nil
        else { return nil }
        return spawned.childID
    }

    /// Why the form cannot be submitted, or nil when it can.
    public var problem: String? {
        if isSpawning { return "Spawning..." }
        if let record, let refusal = AgentFork.refusal(record) { return refusal }
        if spawned != nil { return "The agent has already been created." }
        let directory = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        if directory.isEmpty { return "Enter the working directory on the executor." }
        if !directory.hasPrefix("/") {
            return "The working directory must start with / and is a path on the executor."
        }
        if Self.clean(model) == nil, !hasDefaultModel { return "Choose a model." }
        if let executorProblem { return executorProblem }
        if let budgetProblem = Self.budgetProblem(budget) { return budgetProblem }
        return nil
    }

    /// Whether the agent gets a model without a choice in the form: from the preset or from
    /// Claude Code. The daemon has no default one for fundi, and a fork does not take over that
    /// of its source.
    private var hasDefaultModel: Bool {
        if effectiveKind != "fundi" { return true }
        guard Self.clean(preset) != nil else { return false }
        return presetRow.map { Self.clean($0.model) != nil } ?? true
    }

    /// Why the chosen executor cannot take the agent. The choice stays, because the directory
    /// belongs to that machine.
    private var executorProblem: String? {
        guard executorsLoaded, let executorID else { return nil }
        guard let row = executors.first(where: { $0.id == executorID }) else {
            return "The executor this was last used on is gone. Choose another."
        }
        return row.eligible
            ? nil : "\(Self.executorTitle(row)) cannot take this agent. Choose another executor."
    }

    /// The chosen executor when the daemon does not list it.
    public var missingExecutorID: String? {
        executorID.flatMap { id in executors.contains { $0.id == id } ? nil : id }
    }

    // MARK: - Presets

    private var presetRow: Rafiki_V1_PresetRow? {
        preset.flatMap { name in presets.first { $0.name == name } }
    }

    /// What an empty budget means.
    public var emptyBudgetTitle: String {
        guard let row = presetRow, row.hasMaxCost, row.maxCost > 0 else { return "No limit" }
        return "From preset: \(Self.number(row.maxCost))"
    }

    /// Whether the form has choices that the chosen preset does not.
    public var canSavePreset: Bool {
        (preset == nil || Self.clean(model) != nil || Self.clean(budget) != nil || hasClaudeChoice)
            && Self.budgetProblem(budget) == nil
    }

    /// Whether the operator kept a choice of Claude's own tools that differs from the daemon's.
    private var hasClaudeChoice: Bool { showsClaudeToolsRow && claudeKept != nil }

    /// Opens the editor of a new preset with this form's choices.
    public func startPreset() {
        var row = presetRow ?? .with { $0.kind = kind }
        row.name = ""
        row.description_p = ""
        if let model = Self.clean(model) {
            row.model = model
            row.provider = ""
        }
        if let cost = Self.parsedBudget(budget) { row.maxCost = cost }
        if showsClaudeToolsRow, let kept = claudeKept {
            let daemon = claudeChoice
            if kept.servers != daemon?.servers { row.claudeMcpServers.items = kept.servers }
            if kept.tools != daemon?.tools { row.claudeTools.items = kept.tools }
        }
        newPreset = PresetForm(row, isNew: true, known: presets, client: client, defaults: defaults)
    }

    /// Chooses the preset that was just saved.
    public func adoptPreset(_ row: Rafiki_V1_PresetRow) {
        presets = presets.filter { $0.name != row.name } + [row]
        preset = row.name
        newPreset = nil
    }

    private func fillPlace() {
        guard Place(cwd: cwd, executorID: executorID) == filled, let place = places[preset ?? ""] else {
            return
        }
        cwd = place.cwd
        executorID = place.executorID
        filled = place
    }

    private func rememberUse(_ request: Rafiki_V1_SpawnRequest) {
        places[preset ?? ""] = Place(cwd: request.cwd, executorID: request.executors.first)
        let last = LastUsed(preset: preset, kind: kind, places: places)
        defaults.set(try? JSONEncoder().encode(last), forKey: Self.lastUsedKey(server))
    }

    /// The models last spawned with this kind on this server that it still offers, newest first.
    public var recentModels: [Rafiki_V1_ModelRow] {
        (recentModelIDs[effectiveKind] ?? []).compactMap { id in models.first { $0.id == id } }
    }

    /// What an empty model means: the preset's own model, the daemon's default, or a choice to make.
    public var defaultModelTitle: String {
        guard let name = Self.clean(preset),
            let model = Self.clean(presets.first(where: { $0.name == name })?.model)
        else { return hasDefaultModel ? "Default" : "Choose" }
        return "From preset: \(model)"
    }

    public var emptyModelTitle: String? { hasDefaultModel ? defaultModelTitle : nil }

    /// The chosen model as the form shows it.
    public var modelTitle: String {
        guard !model.isEmpty else { return defaultModelTitle }
        return models.first { $0.id == model }.map(ModelFacts.title) ?? model
    }

    /// The directory suggestions the form offers: the server's recent
    /// directories, then the roots an executor advertises.
    public var directorySuggestions: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for directory in recentDirectories where seen.insert(directory).inserted {
            result.append(directory)
        }
        let ordered = executors.sorted { left, right in
            let leftPinned = left.id == executorID
            let rightPinned = right.id == executorID
            if leftPinned != rightPinned { return leftPinned }
            return left.id < right.id
        }
        for executor in ordered {
            for root in executor.roots {
                let trimmed = root.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
                result.append(trimmed)
            }
        }
        return result
    }

    /// The label an executor row shows: its machine name or id, marked when
    /// disconnected and carrying its exclusion reason when not eligible.
    public static func executorTitle(_ row: Rafiki_V1_ExecutorRow) -> String {
        let machine = row.machine.trimmingCharacters(in: .whitespacesAndNewlines)
        var title = machine.isEmpty ? row.id : machine
        if !row.connected { title += " (disconnected)" }
        if !row.eligible {
            let reason = row.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reason.isEmpty { title += " - \(reason)" }
        }
        return title
    }

    /// The three lists, in parallel. One failing leaves the others.
    public func load() async {
        if let fork, record == nil {
            // Without it the form asks for what is not known.
            if let found = try? await AgentModels.child(client, id: fork.childID, closed: true) {
                adopt(found)
            }
        }
        listTask?.cancel()
        listGeneration += 1
        let generation = listGeneration
        let client = self.client
        let kindUsed = effectiveKind
        async let presetsResult = Self.fetchPresets(client: client)
        async let modelsResult = Self.fetchModels(client: client, kind: kindUsed)
        async let executorsResult = Self.fetchExecutors(client: client, kind: kindUsed)
        let (fetchedPresets, fetchedModels, fetchedExecutors) = await (
            presetsResult, modelsResult, executorsResult
        )
        guard listGeneration == generation else { return }
        var failures: [String] = []
        var reloadFor: String?
        switch fetchedPresets {
        case .success(let rows):
            let before = effectiveKind
            presets = rows
            if let preset, presetRow == nil {
                self.preset = nil
                failures.append("The preset \(preset) is gone.")
            }
            let after = effectiveKind
            if after != before { reloadFor = after }
        case .failure(let failure):
            failures.append(failure.message)
        }
        // The lists that came are for another kind, and would drop choices that are good.
        if let reloadFor, reloadFor != kindUsed {
            reloadLists(for: reloadFor)
            claudeValuesChanged(immediately: true)
            return
        }
        switch fetchedModels {
        case .success(let rows):
            applyModels(rows)
        case .failure(let failure):
            failures.append(failure.message)
        }
        switch fetchedExecutors {
        case .success(let rows):
            applyExecutors(rows)
        case .failure(let failure):
            failures.append(failure.message)
        }
        loadError = Self.summary(failures)
        claudeValuesChanged(immediately: true)
    }

    public func submit() async {
        guard !isSpawning, spawned == nil else { return }
        guard problem == nil else { return }
        let request = spawnRequest()
        isSpawning = true
        error = nil
        defer { isSpawning = false }
        let response: Rafiki_V1_SpawnResponse
        do {
            response = try await SpawnCalls.spawn(client: client, request: request)
        } catch is CancellationError {
            error = Self.lostSpawnMessage
            return
        } catch let rafiki as RafikiError {
            error = Self.spawnFailure(rafiki)
            return
        } catch {
            self.error = error.localizedDescription
            return
        }
        rememberDirectory(cwd)
        rememberModel(request.model, kind: effectiveKind)
        if fork == nil { rememberUse(request) }
        spawned = (response.childID, response.warnings, nil)
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let promptFailure = await sendPrompt(childID: response.childID, text: prompt)
        spawned = (response.childID, response.warnings, promptFailure)
    }

    public func retryPrompt() async {
        guard let current = spawned, current.promptError != nil, !isRetryingPrompt else { return }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isRetryingPrompt = true
        defer { isRetryingPrompt = false }
        let failure = await sendPrompt(childID: current.childID, text: prompt)
        guard let latest = spawned, latest.childID == current.childID else { return }
        spawned = (current.childID, current.warnings, failure)
    }

    /// Fills the form with what the forked agent had, where nothing was typed meanwhile.
    private func adopt(_ found: Rafiki_V1_ChildSummary) {
        record = found
        if Self.clean(cwd) == nil { cwd = found.cwd }
        if preset == nil, let used = Self.clean(found.labels["rafiki/preset"]) {
            let (typedModel, typedBudget) = (model, budget)
            preset = used
            (model, budget) = (typedModel, typedBudget)
        }
        if model.isEmpty { wantedModel = AgentFork.forkModel(of: found) }
        if budget.isEmpty, found.hasMaxCost, found.maxCost > 0 { budget = Self.number(found.maxCost) }
        let allowed = found.executorSet.items
        if executorID == nil, allowed.count == 1, allowed != ["all"] { executorID = allowed[0] }
    }

    private func reloadLists(for kind: String) {
        listTask?.cancel()
        listGeneration += 1
        let generation = listGeneration
        let client = self.client
        listTask = Task { @MainActor [weak self] in
            async let modelsResult = Self.fetchModels(client: client, kind: kind)
            async let executorsResult = Self.fetchExecutors(client: client, kind: kind)
            let (fetchedModels, fetchedExecutors) = await (modelsResult, executorsResult)
            guard let self, self.listGeneration == generation else { return }
            var failures: [String] = []
            switch fetchedModels {
            case .success(let rows):
                self.applyModels(rows)
            case .failure(let failure):
                failures.append(failure.message)
            }
            switch fetchedExecutors {
            case .success(let rows):
                self.applyExecutors(rows)
            case .failure(let failure):
                failures.append(failure.message)
            }
            self.loadError = Self.summary(failures)
        }
    }

    /// One line for each different failure: all lists fail alike when the server is away.
    private static func summary(_ failures: [String]) -> String? {
        var seen: Set<String> = []
        let different = failures.filter { seen.insert($0).inserted }
        return different.isEmpty ? nil : different.joined(separator: "\n")
    }

    private func applyModels(_ rows: [Rafiki_V1_ModelRow]) {
        models = rows
        if let wanted = wantedModel, model.isEmpty {
            model = Self.listed(wanted, in: rows.map(\.id)) ?? ""
            wantedModel = nil
        }
        let chosen = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !chosen.isEmpty, !rows.contains(where: { $0.id == chosen }) {
            model = ""
        }
    }

    /// The listed model for a recorded one, which can lack its provider.
    static func listed(_ model: String, in ids: [String]) -> String? {
        if model.isEmpty { return nil }
        if ids.contains(model) { return model }
        let same = ids.filter { $0.hasSuffix("/\(model)") }
        return same.first { $0 == "anthropic/\(model)" } ?? (same.count == 1 ? same[0] : nil)
    }

    private func applyExecutors(_ rows: [Rafiki_V1_ExecutorRow]) {
        executors = rows
        executorsLoaded = true
    }

    private func spawnRequest(includingClaudeChoice: Bool = true) -> Rafiki_V1_SpawnRequest {
        let directory = Self.clean(cwd) ?? ""
        var request = Rafiki_V1_SpawnRequest()
        if let record {
            request = AgentFork.request(source: record, model: "", name: "", replaces: false)
            // The agent above it can be closed, and what follows comes from the form.
            request.parentChildID = ""
            request.preset = ""
            request.presetKindOverride = false
            request.clearMaxCost()
            if executorID != nil || directory != record.cwd { request.homeExecutor = "" }
        }
        request.cwd = directory
        if let chosenPreset = Self.clean(preset) {
            request.preset = chosenPreset
        } else {
            request.kind = effectiveKind
        }
        if let fork {
            request.forkFrom.childID = fork.childID
            request.forkFrom.cursor = fork.cursor
            request.kind = "fundi"
            // A preset for Claude Code still gives what fundi has too.
            if !request.preset.isEmpty { request.presetKindOverride = true }
        }
        if Self.clean(name) != nil { request.name = name }
        if Self.clean(model) != nil { request.model = model }
        if let chosenExecutor = Self.clean(executorID) {
            request.executors = [chosenExecutor]
        }
        if let cost = Self.parsedBudget(budget) {
            request.maxCost = cost
        }
        if includingClaudeChoice, showsClaudeToolsRow, let kept = claudeKept {
            let daemon = claudeChoice
            if kept.servers != daemon?.servers { request.claudeMcpServers.items = kept.servers }
            if kept.tools != daemon?.tools { request.claudeTools.items = kept.tools }
        }
        return request
    }

    // MARK: - Claude's own tools

    /// Whether the form shows the row for Claude Code's own tools: a claude agent, not a fork.
    public var showsClaudeToolsRow: Bool { fork == nil && effectiveKind == "claude" }

    /// What the row shows: the operator's kept choice without a prefix, else the daemon's choice
    /// with where it came from, else "Default" before an answer.
    public var claudeToolsSummary: String {
        guard showsClaudeToolsRow else { return "" }
        if claudeNeedsNewerServer { return "Needs a newer server" }
        if let kept = claudeKept {
            return ClaudeToolSelection.choiceSummary(servers: kept.servers, tools: kept.tools)
        }
        guard let choice = claudeChoice else { return "Default" }
        return ClaudeToolSelection.plannedSummary(
            servers: choice.servers, tools: choice.tools, source: choice.source)
    }

    /// The machine the daemon names for the planned spawn, or "this machine" when it names none.
    public var claudeMachine: String {
        for name in [claudeChoice?.machine ?? "", claudeListing?.machine ?? ""] {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return "this machine"
    }

    /// The choice query asks the same planned spawn the real spawn would send, without a kept
    /// choice so that the daemon answers its own default or preset.
    private func claudeValuesChanged(immediately: Bool = false) {
        claudeChoiceTask?.cancel()
        claudeChoiceGeneration += 1
        let generation = claudeChoiceGeneration
        claudeChoice = nil
        claudeListing = nil
        guard showsClaudeToolsRow else {
            claudeNeedsNewerServer = false
            return
        }
        let client = self.client
        let spawn = spawnRequest(includingClaudeChoice: false)
        claudeChoiceTask = Task { @MainActor [weak self] in
            if !immediately {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            let answer = await ClaudeToolChoiceCalls.read(client: client, spawn: spawn)
            guard let self, self.claudeChoiceGeneration == generation else { return }
            switch answer {
            case .choice(let choice):
                self.applyClaudeChoice(choice)
            case .needsNewerServer:
                self.claudeChoice = nil
                self.claudeNeedsNewerServer = true
            case .failed:
                break
            }
        }
    }

    private func applyClaudeChoice(_ choice: ClaudeToolChoice) {
        claudeChoice = choice
        claudeNeedsNewerServer = false
        claudeSelection?.setBaseline(servers: choice.servers, tools: choice.tools)
        if let kept = claudeKept, let selection = claudeSelection,
            kept.servers == selection.baselineServerEntries,
            kept.tools == selection.baselineToolEntries
        {
            claudeKept = nil
        }
    }

    /// The choice a listing starts from: the operator's kept lists, else the daemon's.
    private func makeClaudeSelection(_ listing: ClaudeToolListing) -> ClaudeToolSelection {
        let daemon = daemonClaudeLists(listing)
        var selection = ClaudeToolSelection(
            listing: listing,
            servers: claudeKept?.servers ?? daemon.servers,
            tools: claudeKept?.tools ?? daemon.tools)
        selection.setBaseline(servers: daemon.servers, tools: daemon.tools)
        return selection
    }

    private func daemonClaudeLists(
        _ listing: ClaudeToolListing
    ) -> (servers: [String]?, tools: [String]?) {
        if let choice = claudeChoice { return (choice.servers, choice.tools) }
        if listing.choiceSource == "request" { return (nil, nil) }
        return (listing.chosenServers, listing.chosenTools)
    }

    private func sendPrompt(childID: String, text: String) async -> String? {
        do {
            _ = try await SpawnCalls.sendPrompt(client: client, childID: childID, text: text)
            return nil
        } catch is CancellationError {
            return Self.uncertainPromptMessage
        } catch let rafiki as RafikiError {
            switch rafiki.kind {
            case .unavailable, .other(.deadlineExceeded), .other(.canceled):
                return Self.uncertainPromptMessage
            default:
                return rafiki.message.isEmpty ? "The prompt was not sent." : rafiki.message
            }
        } catch {
            return error.localizedDescription
        }
    }

    private func rememberDirectory(_ text: String) {
        guard let directory = Self.clean(text) else { return }
        var updated = recentDirectories.filter { $0 != directory }
        updated.insert(directory, at: 0)
        if updated.count > 8 { updated = Array(updated.prefix(8)) }
        recentDirectories = updated
        defaults.set(updated, forKey: Self.recentKey(server))
    }

    private func rememberModel(_ id: String, kind: String) {
        guard !id.isEmpty else { return }
        let others = (recentModelIDs[kind] ?? []).filter { $0 != id }
        recentModelIDs[kind] = Array(([id] + others).prefix(5))
        defaults.set(recentModelIDs, forKey: Self.recentModelsKey(server))
    }

    private static func resolvedKind(
        preset: String?, kind: String, presets: [Rafiki_V1_PresetRow]
    ) -> String {
        guard let name = clean(preset) else { return kind }
        guard let row = presets.first(where: { $0.name == name }) else { return "fundi" }
        let rowKind = row.kind.trimmingCharacters(in: .whitespacesAndNewlines)
        return rowKind.isEmpty ? "fundi" : rowKind
    }

    private static func clean(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    static func parsedBudget(_ text: String) -> Double? {
        guard let typed = clean(text) else { return nil }
        let formatter = NumberFormatter()
        formatter.locale = Locale.current
        formatter.numberStyle = .decimal
        formatter.isLenient = false
        guard let number = formatter.number(from: typed) else { return nil }
        let value = number.doubleValue
        guard value.isFinite else { return nil }
        return value
    }

    /// The number as `parsedBudget` reads it back.
    static func number(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = 4
        return formatter.string(from: value as NSNumber) ?? "\(value)"
    }

    static func budgetProblem(_ text: String) -> String? {
        guard clean(text) != nil else { return nil }
        guard let value = parsedBudget(text) else {
            return "Enter a budget above 0. Leave it empty for no limit."
        }
        if value == 0 { return "A budget of 0 spends nothing. Leave it empty for no limit." }
        if value < 0 { return "Enter a budget above 0. Leave it empty for no limit." }
        return nil
    }

    private static let lostSpawnMessage =
        "The agent may have been created. Check the list before trying again."
    private static let uncertainPromptMessage =
        "The prompt may have been sent. Trying again may send it twice."

    private static func spawnFailure(_ error: RafikiError) -> String {
        switch error.kind {
        case .unavailable, .other(.deadlineExceeded), .other(.canceled):
            return lostSpawnMessage
        default:
            return error.message.isEmpty ? "The spawn failed." : error.message
        }
    }

    private static func recentModelsKey(_ server: UUID) -> String {
        "recentModels.\(server.uuidString)"
    }

    private static func lastUsedKey(_ server: UUID) -> String {
        "lastSpawn.\(server.uuidString)"
    }

    private static func recentKey(_ server: UUID) -> String {
        "recentDirectories.\(server.uuidString)"
    }

    private static func loadRecentDirectories(defaults: UserDefaults, server: UUID) -> [String] {
        defaults.stringArray(forKey: recentKey(server)) ?? []
    }

    private nonisolated static func fetchPresets(
        client: RafikiClient
    ) async -> Result<[Rafiki_V1_PresetRow], SpawnListError> {
        do {
            return .success(try await SpawnCalls.presets(client))
        } catch {
            return .failure(
                SpawnListError(message: Self.message(for: error, fallback: "The presets did not load.")))
        }
    }

    private nonisolated static func fetchModels(
        client: RafikiClient, kind: String
    ) async -> Result<[Rafiki_V1_ModelRow], SpawnListError> {
        do {
            return .success(try await SpawnCalls.models(client, kind: kind))
        } catch {
            return .failure(
                SpawnListError(message: Self.message(for: error, fallback: "The models did not load.")))
        }
    }

    private nonisolated static func fetchExecutors(
        client: RafikiClient, kind: String
    ) async -> Result<[Rafiki_V1_ExecutorRow], SpawnListError> {
        do {
            return .success(try await SpawnCalls.executors(client, kind: kind))
        } catch {
            return .failure(
                SpawnListError(message: Self.message(for: error, fallback: "The executors did not load.")))
        }
    }

    private nonisolated static func message(for error: any Error, fallback: String) -> String {
        if let rafiki = error as? RafikiError, !rafiki.message.isEmpty { return rafiki.message }
        let described = error.localizedDescription
        return described.isEmpty ? fallback : described
    }
}

extension SpawnForm: ClaudeToolsChoosing {
    public var claudeReady: Bool { true }
    public var claudeLoadError: String? { nil }
    public var claudeListingTarget: ClaudeToolTarget? {
        guard showsClaudeToolsRow, Self.clean(cwd) != nil else { return nil }
        return .planned(spawnRequest(includingClaudeChoice: true))
    }
    public var claudeListingProblem: String? {
        guard showsClaudeToolsRow, Self.clean(cwd) == nil else { return nil }
        return "Enter the working directory first."
    }
    public var claudeBusy: Bool { isSpawning }
    public var claudeCanConfirm: Bool { !isSpawning }
    public var claudeBlocksDismissal: Bool { isSpawning || workingClaudeToolsChanged }

    /// Whether the checklist holds a change the operator has not kept or discarded.
    private var workingClaudeToolsChanged: Bool {
        guard let selection = claudeSelection else { return false }
        if let kept = claudeKept {
            return selection.serverEntries != kept.servers || selection.toolEntries != kept.tools
        }
        return selection.serversToSend != nil || selection.toolsToSend != nil
    }
    public var claudeConfirmTitle: String { "Done" }
    public var claudeResetTitle: String? {
        claudeChoice?.source == "preset" ? "Use preset" : "Use default"
    }
    public var claudeWarnings: [String] { [] }
    public var claudeError: String? { nil }
    public var showsClaudeToolsStatus: Bool { false }

    public func claudeRestartNotice(isExited: Bool) -> String? { nil }

    public func prepareClaudeTools() async {}

    public func adoptClaudeListing(_ listing: ClaudeToolListing) {
        guard showsClaudeToolsRow else { return }
        claudeListing = listing
        if claudeKept == nil, listing.choiceSource != "request" {
            applyClaudeChoice(
                ClaudeToolChoice(
                    servers: listing.chosenServers, tools: listing.chosenTools,
                    source: listing.choiceSource, machine: listing.machine))
        }
        if claudeSelection == nil {
            claudeSelection = makeClaudeSelection(listing)
        } else {
            claudeSelection?.updateListing(listing)
        }
    }

    public func discardClaudeTools() {
        guard let listing = claudeListing else { return }
        claudeSelection = makeClaudeSelection(listing)
    }

    public func resetClaudeTools() {
        claudeKept = nil
        guard let listing = claudeListing else { return }
        claudeSelection = makeClaudeSelection(listing)
    }

    public func confirmClaudeTools() async -> Bool {
        guard let selection = claudeSelection else { return true }
        if selection.serversToSend != nil || selection.toolsToSend != nil {
            claudeKept = ClaudeToolKept(
                servers: selection.serverEntries, tools: selection.toolEntries)
        } else {
            claudeKept = nil
        }
        return true
    }
}

/// The confirmation shown before an unsent prompt is discarded.
public enum SpawnDiscardText {
    public static let title = "Discard prompt?"
    public static let message = "Your prompt has not been sent and will be discarded."
}

/// The unary calls, kept out of the main actor so their request closures are
/// not isolated to it.
private enum SpawnCalls {
    static func presets(_ client: RafikiClient) async throws -> [Rafiki_V1_PresetRow] {
        let response: Rafiki_V1_ListPresetsResponse = try await client.call { control in
            await control.listPresets(request: Rafiki_V1_ListPresetsRequest())
        }
        return response.rows
    }

    static func models(_ client: RafikiClient, kind: String) async throws -> [Rafiki_V1_ModelRow] {
        let response: Rafiki_V1_ListModelsResponse = try await client.call { control in
            await control.listModels(
                request: Rafiki_V1_ListModelsRequest.with { $0.kind = kind })
        }
        return response.models
    }

    static func executors(_ client: RafikiClient, kind: String) async throws -> [Rafiki_V1_ExecutorRow] {
        let response: Rafiki_V1_ListExecutorsResponse = try await client.call { control in
            await control.listExecutors(
                request: Rafiki_V1_ListExecutorsRequest.with { $0.kind = kind })
        }
        return response.rows
    }

    static func spawn(
        client: RafikiClient, request: Rafiki_V1_SpawnRequest
    ) async throws -> Rafiki_V1_SpawnResponse {
        try await client.call { control in
            await control.spawn(request: request)
        }
    }

    static func sendPrompt(
        client: RafikiClient, childID: String, text: String
    ) async throws -> Rafiki_V1_SendResponse {
        try await client.call { control in
            await control.send(
                request: .with {
                    $0.childID = childID
                    $0.mode = .prompt
                    $0.blocks = [
                        Rafiki_V1_ContentBlock.with {
                            $0.text = Rafiki_V1_TextBlock.with { $0.text = text }
                        }
                    ]
                })
        }
    }
}
