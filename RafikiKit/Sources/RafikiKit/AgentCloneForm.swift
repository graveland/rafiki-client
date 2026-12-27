import Foundation
import Observation
import RafikiSDK

/// Copies an agent: a new one that starts from the conversation of the source, which goes on as it
/// was and keeps its subagents and schedules.
@MainActor @Observable
public final class AgentCloneForm: Identifiable, ModelChoosing {
    public let id: String
    public let title: String
    /// Whether the source runs Claude Code, which its copy does not.
    public let isClaude: Bool
    /// Replaced when a new session opens: the old client is shut down.
    public var client: RafikiClient
    public var name: String
    public var model = ""
    public var modelQuery: ModelQuery {
        didSet { modelQuery.save(in: defaults) }
    }

    public private(set) var models: [Rafiki_V1_ModelRow] = []
    public private(set) var loadError: String?
    public private(set) var isWorking = false
    public private(set) var error: String?
    public private(set) var cloneID: String?
    /// What the daemon said about the new agent.
    public private(set) var notices: [String] = []

    private var source: Rafiki_V1_ChildSummary?
    @ObservationIgnored private let defaults: UserDefaults

    public init(agent: Agent, client: RafikiClient, defaults: UserDefaults) {
        self.id = agent.id
        self.title = agent.title
        self.isClaude = agent.kind == "claude"
        self.client = client
        self.name = agent.name.isEmpty ? "" : "\(agent.name)-copy"
        self.defaults = defaults
        self.modelQuery = .saved(in: defaults)
    }

    public var recentModels: [Rafiki_V1_ModelRow] { [] }
    public var emptyModelTitle: String? { nil }

    public var modelTitle: String {
        models.first { $0.id == model }.map(ModelFacts.title) ?? model
    }

    public func load() async {
        guard source == nil else { return }
        error = nil
        let client = client
        async let listed = AgentModels.list(client, kind: "fundi")
        do {
            let child = try await AgentModels.child(client, id: id)
            source = child
            if model.isEmpty { model = AgentFork.forkModel(of: child) }
            error = AgentFork.refusal(child)
        } catch is CancellationError {
        } catch {
            self.error = Self.text(error)
        }
        let list = await listed
        models = list.rows
        loadError = list.error
    }

    public var canSubmit: Bool {
        guard let source, !isWorking, cloneID == nil else { return false }
        return AgentFork.refusal(source) == nil && !model.isEmpty
    }

    public func submit() async {
        guard canSubmit, let source else { return }
        isWorking = true
        error = nil
        defer { isWorking = false }
        do {
            let row = models.first { $0.id == model }
            let spawned = try await AgentFork.spawn(
                client, source: source, model: model,
                window: row.flatMap { $0.hasContextWindow ? $0.contextWindow : nil },
                name: name.trimmingCharacters(in: .whitespacesAndNewlines), replaces: false)
            notices = spawned.warnings
            cloneID = spawned.childID
        } catch {
            self.error = Self.text(error)
        }
    }

    private static func text(_ error: any Error) -> String {
        if let rafiki = error as? RafikiError, !rafiki.message.isEmpty { return rafiki.message }
        return error.localizedDescription
    }
}

/// The calls the edit and clone forms share, kept out of the main actor so their request closures
/// are not isolated to it.
enum AgentModels {
    static func list(
        _ client: RafikiClient, kind: String
    ) async -> (rows: [Rafiki_V1_ModelRow], error: String?) {
        do {
            let response: Rafiki_V1_ListModelsResponse = try await client.call { control in
                await control.listModels(request: .with { $0.kind = kind })
            }
            return (response.models, nil)
        } catch {
            return ([], (error as? RafikiError)?.message ?? error.localizedDescription)
        }
    }

    /// A closed agent only answers when `closed` asks for its record.
    static func child(
        _ client: RafikiClient, id: String, closed: Bool = false
    ) async throws -> Rafiki_V1_ChildSummary {
        let response: Rafiki_V1_GetChildResponse = try await client.call { control in
            await control.getChild(
                request: .with {
                    $0.childID = id
                    $0.includeClosed = closed
                })
        }
        return response.child
    }

    /// Sends a slash command, which the daemon takes only as a prompt.
    static func command(_ client: RafikiClient, id: String, _ text: String) async throws {
        _ = try await client.call { control in
            await control.send(
                request: .with { request in
                    request.childID = id
                    request.mode = .prompt
                    request.blocks = [
                        .with { block in block.text = .with { $0.text = text } }
                    ]
                })
        }
    }
}
