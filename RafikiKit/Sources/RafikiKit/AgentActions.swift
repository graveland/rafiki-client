import Foundation
import RafikiSDK

/// The operator's agent actions. Nothing here retries, and every action ends
/// with a refreshed agent list.
@MainActor public final class AgentActions {
    private let client: RafikiClient
    private let agents: AgentStore

    public init(client: RafikiClient, agents: AgentStore) {
        self.client = client
        self.agents = agents
    }

    public func resume(_ id: String) async throws {
        do {
            try await AgentActionCalls.resume(client: client, id: id)
        } catch {
            await agents.refresh()
            throw error
        }
        await agents.refresh()
    }

    public func kill(_ id: String, includingDescendants: Bool) async throws {
        try await kill(id, scope: includingDescendants ? .targetAndDescendants : .targetOnly)
    }

    /// Stops the agent, and whatever the scope takes with it. The daemon refuses
    /// `.exitedDescendantsOnly`: killing something already exited is meaningless.
    public func kill(_ id: String, scope: AgentScope) async throws {
        do {
            _ = try await AgentActionCalls.kill(
                client: client, id: id, scope: Self.proto(scope))
        } catch {
            await agents.refresh()
            throw error
        }
        await agents.refresh()
    }

    /// Protects the agent from being closed, or clears that. Only a user credential may write
    /// this label; a server that does not know it yet refuses the write.
    public func setCloseProtection(_ id: String, on: Bool) async throws {
        do {
            try await AgentActionCalls.setLabels(
                client: client, id: id,
                set: on ? [CloseProtection.label: CloseProtection.setValue] : [:],
                remove: on ? [] : [CloseProtection.label])
        } catch {
            await agents.refresh()
            throw error
        }
        await agents.refresh()
    }

    /// Runs one of the agent's own slash commands, such as `/clear`.
    public func command(_ id: String, _ text: String) async throws {
        try await AgentModels.command(client, id: id, text)
    }

    /// Closes every exited agent the caller owns, and answers the ids it closed. The sweep never
    /// stops a running agent, and every transcript is kept.
    public func closeAllExited() async throws -> [String] {
        let closed: [String]
        do {
            closed = try await AgentActionCalls.closeAllExited(client: client)
        } catch {
            await agents.refresh()
            throw error
        }
        await agents.refresh()
        return closed
    }

    /// A live agent is stopped first, as the cockpit's close does. Returns a warning when the
    /// stop could not be confirmed.
    public func close(_ id: String, includingDescendants: Bool) async throws -> String? {
        try await close(id, scope: includingDescendants ? .targetAndDescendants : .targetOnly)
    }

    /// Closes the agent with the scope asked for. A scope that takes the target or its
    /// descendants stops first; one that takes only exited rows stops nothing.
    public func close(_ id: String, scope: AgentScope) async throws -> String? {
        do {
            let warning = try await stopForClose(id: id, scope: scope)
            try await AgentActionCalls.close(client: client, id: id, scope: Self.proto(scope))
            await agents.refresh()
            return warning
        } catch {
            await agents.refresh()
            throw error
        }
    }

    /// The stop a close sends before it closes, as the cockpit's close does: the target when the
    /// scope includes it, the descendants when it includes them, and nothing at all for a close
    /// that takes only exited rows (`rafiki close` stops a live target first, though: `x` on a
    /// live agent is a stop, the GUI's Close is a close of whatever it names).
    private func stopForClose(id: String, scope: AgentScope) async throws -> String? {
        guard scope != .exitedDescendantsOnly else { return nil }
        let targetLive = agents.tree.agent(id)?.display != .exited
        let liveBelow = agents.tree.descendants(of: id).contains { $0.display != .exited }
        let stops: Bool
        switch scope {
        case .targetOnly: stops = targetLive
        case .targetAndDescendants: stops = targetLive || liveBelow
        case .descendantsOnly: stops = liveBelow
        case .exitedDescendantsOnly: stops = false
        }
        guard stops else { return nil }
        do {
            let response = try await AgentActionCalls.kill(
                client: client, id: id, scope: Self.proto(scope))
            if !response.stopUnconfirmedIds.isEmpty {
                return Self.unconfirmedWarning(response.stopUnconfirmedIds)
            }
            return nil
        } catch let error as RafikiError {
            if error.reason == "child_exited" { return nil }
            if error.reason == "exited_stop_unconfirmed" {
                return "the stop could not be confirmed"
            }
            throw error
        }
    }

    private static func unconfirmedWarning(_ ids: [String]) -> String {
        ids.count == 1
            ? "the stop of 1 agent could not be confirmed"
            : "the stops of \(ids.count) agents could not be confirmed"
    }

    private static func proto(_ scope: AgentScope) -> Rafiki_V1_DescendantScope {
        switch scope {
        case .targetOnly: return .targetOnly
        case .targetAndDescendants: return .targetAndDescendants
        case .descendantsOnly: return .descendantsOnly
        case .exitedDescendantsOnly: return .exitedDescendantsOnly
        }
    }
}

/// The unary calls, kept out of the main actor so their request closures are
/// not isolated to it.
private enum AgentActionCalls {
    static func resume(client: RafikiClient, id: String) async throws {
        _ = try await client.call { control in
            await control.resume(request: .with { $0.childID = id })
        }
    }

    static func kill(client: RafikiClient, id: String, scope: Rafiki_V1_DescendantScope)
        async throws -> Rafiki_V1_KillResponse
    {
        try await client.call { control in
            await control.kill(
                request: .with {
                    $0.childID = id
                    $0.scope = scope
                })
        }
    }

    static func close(client: RafikiClient, id: String, scope: Rafiki_V1_DescendantScope)
        async throws
    {
        _ = try await client.call { control in
            await control.close(
                request: .with {
                    $0.childID = id
                    $0.scope = scope
                })
        }
    }

    /// Sets and removes labels on one child. The caller has already decided which keys it may
    /// write: close protection is the one reserved key an operator may set, and only from here.
    static func setLabels(
        client: RafikiClient, id: String, set: [String: String], remove: [String]
    ) async throws {
        _ = try await client.call { control in
            await control.setLabels(
                request: .with {
                    $0.childID = id
                    $0.set = set
                    $0.remove = remove
                })
        }
    }

    /// The whole fleet the caller owns, no age filter: every exited agent goes.
    static func closeAllExited(client: RafikiClient) async throws -> [String] {
        let response: Rafiki_V1_CloseAllExitedResponse = try await client.call { control in
            await control.closeAllExited(request: .with { _ in })
        }
        return response.childIds
    }
}
