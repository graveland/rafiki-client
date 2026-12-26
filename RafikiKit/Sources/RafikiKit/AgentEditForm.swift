import Foundation
import Observation
import RafikiSDK

/// The edit form of one agent: its name, budget and settings.
///
/// It opens on what the daemon holds and sends only what changed. The daemon takes the fields in
/// up to four calls, so a save can stop halfway: what was taken counts as saved, the rest stays
/// typed, and a second save sends only that.
@MainActor @Observable
public final class AgentEditForm: Identifiable {
    /// Everything the operator can change.
    struct Values: Equatable {
        var name = ""
        var maxCost: Double?
        var maxChildren: Int32?
        /// Nil for an agent whose executors come from a selector.
        var allExecutors: Bool?
        var executors: Set<String> = []
        var secrets: [String] = []
        var onlyResults = false
        var contextWarning = "default"
        var providerKeys: [String: String] = [:]
    }

    public struct Executor: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
    }

    public let id: String
    public let title: String
    /// Whether another agent spawned it, which its turns can wake.
    public let hasParent: Bool
    /// Replaced when a new session opens: the old client is shut down.
    public var client: RafikiClient

    public var name = ""
    /// USD in the operator's number format. Empty is no limit.
    public var budget = ""
    public var maxChildren = ""
    public var allExecutors = false {
        didSet { if allExecutors != oldValue { executorsTouched = true } }
    }
    public private(set) var chosenExecutors: Set<String> = []
    /// Names and patterns, separated by commas.
    public var secrets = ""
    public var onlyResults = false
    public var contextWarning = "default"
    public var providerKeys: [String: String] = [:]
    /// What to add to the routing, such as `prefer=fireworks`.
    public var routingChange = ""

    public private(set) var kind = ""
    public private(set) var routing = ""
    public private(set) var spent: Double?
    public private(set) var executors: [Executor] = []
    /// The names of the operator's keys, for each provider with one.
    public private(set) var keyNames: [String: [String]] = [:]
    public private(set) var isLoaded = false
    public private(set) var isSaving = false
    public private(set) var isDone = false
    public private(set) var error: String?

    private var stored = Values()
    private var executorsTouched = false

    public init(agent: Agent, client: RafikiClient) {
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
        do {
            let child = try await AgentEditCalls.child(client, id: id)
            install(child, machines: await machines ?? [], keys: await keys ?? [])
        } catch is CancellationError {
        } catch {
            self.error = Self.text(error)
        }
    }

    private func install(
        _ child: Rafiki_V1_ChildSummary, machines: [Rafiki_V1_ExecutorRow],
        keys: [Rafiki_V1_ProviderKeyRow]
    ) {
        kind = child.kind
        routing = child.routing
        spent = child.hasCostUsd ? child.costUsd : nil
        var values = Values()
        values.name = child.name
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
        stored = values

        name = values.name
        budget = values.maxCost.map(Self.number) ?? ""
        maxChildren = values.maxChildren.map { String($0) } ?? ""
        allExecutors = values.allExecutors ?? false
        chosenExecutors = values.executors
        secrets = values.secrets.joined(separator: ", ")
        onlyResults = values.onlyResults
        contextWarning = values.contextWarning
        providerKeys = values.providerKeys
        executorsTouched = false

        let known = machines.map {
            Executor(id: $0.id, title: SpawnForm.executorTitle($0))
        }
        let missing = values.executors.subtracting(known.map(\.id)).sorted()
        executors = known + missing.map { Executor(id: $0, title: $0) }
        keyNames = Dictionary(grouping: keys, by: \.provider).mapValues { $0.map(\.name).sorted() }
        isLoaded = true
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

    public func setExecutor(_ id: String, chosen: Bool) {
        executorsTouched = true
        if chosen { chosenExecutors.insert(id) } else { chosenExecutors.remove(id) }
    }

    /// Why the form cannot be saved, or nil when it can.
    public var problem: String? {
        guard isLoaded else { return nil }
        if cleanName.isEmpty, !stored.name.isEmpty { return "Enter a name." }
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
                || settingsRequest() != nil || !cleanRouting.isEmpty)
    }

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var cleanRouting: String {
        hasRouting ? routingChange.trimmingCharacters(in: .whitespacesAndNewlines) : ""
    }
    private var typedChildren: Int32? {
        Int32(maxChildren.trimmingCharacters(in: .whitespaces)).flatMap { $0 >= 0 ? $0 : nil }
    }
    private var typedSecrets: [String] {
        secrets.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var nameChange: String? { cleanName == stored.name ? nil : cleanName }
    /// The daemon's 0 is "no limit".
    private var costChange: Double? {
        // Compared as text too: the field rounds what it shows.
        guard budget != (stored.maxCost.map(Self.number) ?? "") else { return nil }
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
        if typedSecrets != stored.secrets {
            request.secrets = .with { $0.items = typedSecrets }
        }
        if onlyResults != stored.onlyResults { request.notify = onlyResults ? "result" : "all" }
        if contextWarning != stored.contextWarning { request.contextWarning = contextWarning }
        let keys = providerKeys.filter { !$0.value.isEmpty && stored.providerKeys[$0.key] != $0.value }
        if !keys.isEmpty { request.providerKeys.keys = keys }
        guard request != Rafiki_V1_SetSettingsRequest() else { return nil }
        request.childID = id
        return request
    }

    // MARK: - Saving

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
                try await AgentEditCalls.settings(client, request)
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
            }
            if !cleanRouting.isEmpty {
                routing = try await AgentEditCalls.routing(client, id: id, delta: cleanRouting)
                routingChange = ""
            }
            isDone = true
        } catch {
            self.error = Self.text(error)
        }
    }

    private static func text(_ error: any Error) -> String {
        if let rafiki = error as? RafikiError, !rafiki.message.isEmpty { return rafiki.message }
        return error.localizedDescription
    }

    /// The number as `SpawnForm.parsedBudget` reads it back.
    private static func number(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.maximumFractionDigits = 4
        return formatter.string(from: value as NSNumber) ?? "\(value)"
    }
}

/// The unary calls, kept out of the main actor so their request closures are not isolated to it.
private enum AgentEditCalls {
    static func child(_ client: RafikiClient, id: String) async throws -> Rafiki_V1_ChildSummary {
        let response: Rafiki_V1_GetChildResponse = try await client.call { control in
            await control.getChild(request: .with { $0.childID = id })
        }
        return response.child
    }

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

    static func settings(_ client: RafikiClient, _ request: Rafiki_V1_SetSettingsRequest) async throws {
        _ = try await client.call { control in await control.setSettings(request: request) }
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
