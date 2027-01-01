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
        let scope = Self.scope(includingDescendants)
        do {
            _ = try await AgentActionCalls.kill(client: client, id: id, scope: scope)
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

    /// A live agent is stopped first. Returns a warning when the stop could not be confirmed.
    public func close(_ id: String, includingDescendants: Bool) async throws -> String? {
        let scope = Self.scope(includingDescendants)
        do {
            let warning = try await stopIfLive(id: id, scope: scope)
            try await AgentActionCalls.close(client: client, id: id, scope: scope)
            await agents.refresh()
            return warning
        } catch {
            await agents.refresh()
            throw error
        }
    }

    private func stopIfLive(id: String, scope: Rafiki_V1_DescendantScope) async throws -> String? {
        if agents.tree.agent(id)?.display == .exited {
            guard scope == .targetAndDescendants else { return nil }
            guard agents.tree.descendants(of: id).contains(where: { $0.display != .exited }) else {
                return nil
            }
        }
        do {
            let response = try await AgentActionCalls.kill(client: client, id: id, scope: scope)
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

    private static func scope(_ includingDescendants: Bool) -> Rafiki_V1_DescendantScope {
        includingDescendants ? .targetAndDescendants : .targetOnly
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

    /// The whole fleet the caller owns, no age filter: every exited agent goes.
    static func closeAllExited(client: RafikiClient) async throws -> [String] {
        let response: Rafiki_V1_CloseAllExitedResponse = try await client.call { control in
            await control.closeAllExited(request: .with { _ in })
        }
        return response.childIds
    }
}
