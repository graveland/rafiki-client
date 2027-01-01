import Foundation
import RafikiSDK

/// How a conversation gets another model or a copy.
///
/// The daemon resolves an agent's model when it spawns. Only a running Claude Code agent can be
/// restarted on another model, and only one of Anthropic's own. Everything else is a fork: a new
/// `fundi` agent that starts from the last completed turn of the old one, which `rafiki models
/// switch` then closes (`cmd/rafiki/cmd_models_switch.go`).
public enum AgentFork {
    public enum Route: Equatable, Sendable {
        /// The agent restarts on this bare Anthropic id and stays the same agent.
        case restart(String)
        /// A new agent on the model takes over.
        case fork
    }

    public static func route(source: Rafiki_V1_ChildSummary, to model: String) -> Route {
        guard source.kind == "claude", source.status != "exited",
            restartID(source.model) != nil, let target = restartID(model)
        else { return .fork }
        return .restart(target)
    }

    /// The id a running Claude Code agent can restart on, or nil.
    static func restartID(_ model: String) -> String? {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let bare = trimmed.hasPrefix("anthropic/") ? String(trimmed.dropFirst(10)) : trimmed
        return !bare.contains("/") && bare.lowercased().hasPrefix("claude") ? bare : nil
    }

    /// The model a fork runs on when the operator keeps the source's. A name without a provider is
    /// an alias to the daemon, and Claude Code's own ids have none.
    public static func forkModel(of source: Rafiki_V1_ChildSummary) -> String {
        source.kind == "claude" && !source.model.contains("/")
            ? "anthropic/\(source.model)" : source.model
    }

    /// Why the agent cannot be forked, or nil when it can.
    public static func refusal(_ source: Rafiki_V1_ChildSummary) -> String? {
        if source.kind == "script" { return "A script has no conversation to copy." }
        if source.labels["rafiki/sandbox"] == "1" {
            return "This agent runs in a sandbox, and a copy would run outside of it."
        }
        return nil
    }

    /// The spawn that forks `source`. A fork that replaces its source also takes its schedules and
    /// its subagents; a clone leaves them. A claude target also takes the source's own Claude Code
    /// servers and built-in tools; an absent source list becomes `["all"]` when the source is claude,
    /// because absent on a claude agent means everything while absent on a spawn means the defaults,
    /// and a non-claude source leaves both out; an empty source list stays empty, and another target
    /// kind leaves both out.
    static func request(
        source: Rafiki_V1_ChildSummary, model: String, name: String, replaces: Bool,
        kind: String = "fundi"
    ) -> Rafiki_V1_SpawnRequest {
        .with {
            $0.forkFrom.childID = source.childID
            $0.kind = kind
            $0.model = model
            $0.name = name
            $0.cwd = source.cwd
            $0.parentChildID = source.parentChildID
            $0.homeExecutor = home(of: source)
            if source.hasExecutorSet { $0.executors = source.executorSet.items }
            if !source.secretSet.isEmpty { $0.secrets.items = source.secretSet }
            if source.hasMaxCost, source.maxCost > 0 { $0.maxCost = source.maxCost }
            if source.hasMaxChildren { $0.maxChildren = source.maxChildren }
            $0.notify = source.notify
            // The daemon keeps these namespaces and the owner for itself and refuses them.
            $0.labels = source.labels.filter {
                !$0.key.hasPrefix("rafiki/") && !$0.key.hasPrefix("fundi/") && $0.key != "owner"
            }
            if let preset = source.labels["rafiki/preset"], !preset.isEmpty {
                $0.preset = preset
                $0.presetKindOverride = true
            }
            if replaces {
                $0.carrySchedulesFrom = source.childID
                $0.adoptChildrenFrom = source.childID
            }
            if kind == "claude" {
                if source.hasClaudeMcpServers {
                    $0.claudeMcpServers.items = source.claudeMcpServers.items
                } else if source.kind == "claude" {
                    $0.claudeMcpServers.items = ["all"]
                }
                if source.hasClaudeTools {
                    $0.claudeTools.items = source.claudeTools.items
                } else if source.kind == "claude" {
                    $0.claudeTools.items = ["all"]
                }
            }
        }
    }

    /// The machine whose directory and project instructions the agent uses. For Claude Code that is
    /// the one it runs on. Empty lets the daemon choose, which it must when the agent may not use
    /// that machine's tools.
    private static func home(of source: Rafiki_V1_ChildSummary) -> String {
        if let home = source.labels["rafiki/home-executor"], !home.isEmpty { return home }
        guard source.kind == "claude", let launch = source.labels["rafiki/executor"] else { return "" }
        let allowed = source.executorSet.items
        return allowed == ["all"] || allowed.contains(launch) ? launch : ""
    }

    /// Why the conversation does not fit the model, or nil when it does or when nobody knows.
    static func overflow(tokens: Int64?, window: Int32?) -> String? {
        guard let tokens, let window, window > 0, tokens > Int64(window) else { return nil }
        let size = ModelFacts.tokens(Int32(clamping: tokens))
        return "The conversation holds about \(size) tokens and this model takes "
            + "\(ModelFacts.tokens(window)). Compact it first, or choose a larger model."
    }

    /// Forks `source` and returns the new agent. Throws when nothing was created.
    static func spawn(
        _ client: RafikiClient, source: Rafiki_V1_ChildSummary, model: String, window: Int32?,
        name: String, replaces: Bool
    ) async throws -> Rafiki_V1_SpawnResponse {
        if let refusal = refusal(source) {
            throw RafikiError(.other(.failedPrecondition), message: refusal)
        }
        let tokens = await AgentForkCalls.contextTokens(client, id: source.childID)
        if let overflow = overflow(tokens: tokens, window: window) {
            throw RafikiError(.other(.failedPrecondition), message: overflow)
        }
        let request = request(source: source, model: model, name: name, replaces: replaces)
        return try await AgentForkCalls.spawn(client, request)
    }

    /// Finishes a replacement: closes the source, whose close protection the new agent already
    /// carries, and gives the new agent its name and what a spawn
    /// cannot carry. Both agents exist until the close, so a step that fails is told and the rest
    /// still runs, except that the name is free only once the source is closed.
    static func replace(
        _ client: RafikiClient, source: Rafiki_V1_ChildSummary, with id: String
    ) async -> [String] {
        var problems: [String] = []
        func step(_ what: String, _ work: () async throws -> Void) async -> Bool {
            do {
                try await work()
                return true
            } catch {
                let reason = (error as? RafikiError)?.message ?? error.localizedDescription
                problems.append("\(what): \(reason)")
                return false
            }
        }
        let closed = await step("The old agent is still open") {
            // Before the stop: a close refused after it would leave the agent stopped.
            if CloseProtection.isProtected(source.labels) {
                try await AgentForkCalls.unprotect(client, id: source.childID)
            }
            try await AgentForkCalls.close(client, id: source.childID)
        }
        if closed, !source.name.isEmpty {
            _ = await step("The new agent did not get the name") {
                try await AgentForkCalls.rename(client, id: id, name: source.name)
            }
        }
        if !source.contextWarning.isEmpty {
            _ = await step("The context warning was not carried over") {
                try await AgentForkCalls.contextWarning(client, id: id, level: source.contextWarning)
            }
        }
        if !source.routing.isEmpty {
            _ = await step("The routing was not carried over") {
                try await AgentForkCalls.routing(client, id: id, spec: source.routing)
            }
        }
        return problems
    }
}

/// The unary calls, kept out of the main actor so their request closures are not isolated to it.
private enum AgentForkCalls {
    /// The size of the prompt that the source's next call carries, from its last retained turn.
    /// Nil when no turn is retained or the read fails: an unknown size refuses nothing.
    static func contextTokens(_ client: RafikiClient, id: String) async -> Int64? {
        let request = Rafiki_V1_StreamEventsRequest.with {
            $0.subject.child = id
            $0.tier = .durable
            $0.types = ["turn_end"]
            $0.cursor.ordinals = [id: -1]
        }
        var tokens: Int64?
        do {
            // The stream stays open after the replay, so its silence is the end.
            for try await item in client.stream(request, idle: .seconds(2), open: { $0.streamEvents() }) {
                guard case .message(let event) = item, case .turnEnd(let end)? = event.payload,
                    end.hasUsage
                else { continue }
                let usage = end.usage
                tokens = usage.inputTokens + usage.cacheReadTokens + usage.cacheWriteTokens
            }
        } catch {
            return tokens
        }
        return tokens
    }

    static func spawn(
        _ client: RafikiClient, _ request: Rafiki_V1_SpawnRequest
    ) async throws -> Rafiki_V1_SpawnResponse {
        try await client.call { control in await control.spawn(request: request) }
    }

    static func close(_ client: RafikiClient, id: String) async throws {
        do {
            _ = try await client.call { control in
                await control.kill(
                    request: .with {
                        $0.childID = id
                        $0.scope = .targetOnly
                    })
            }
        } catch let error as RafikiError
            where error.reason == "child_exited" || error.reason == "exited_stop_unconfirmed"
        {}
        _ = try await client.call { control in
            await control.close(
                request: .with {
                    $0.childID = id
                    $0.scope = .targetOnly
                })
        }
    }

    static func unprotect(_ client: RafikiClient, id: String) async throws {
        _ = try await client.call { control in
            await control.setLabels(
                request: .with {
                    $0.childID = id
                    $0.remove = [CloseProtection.label]
                })
        }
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

    static func contextWarning(_ client: RafikiClient, id: String, level: String) async throws {
        _ = try await client.call { control in
            await control.setSettings(
                request: .with {
                    $0.childID = id
                    $0.contextWarning = level
                })
        }
    }

    static func routing(_ client: RafikiClient, id: String, spec: String) async throws {
        _ = try await client.call { control in
            await control.setRouting(
                request: .with {
                    $0.childID = id
                    $0.delta = spec
                })
        }
    }
}
