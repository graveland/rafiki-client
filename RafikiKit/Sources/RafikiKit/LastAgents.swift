import Foundation

/// The agent that was open last on each server, to return to it with the server.
@MainActor
public final class LastAgents {
    private let defaults: UserDefaults
    private var openWhileAway: String?

    public init(defaults: UserDefaults) { self.defaults = defaults }

    public func remember(_ agent: String, server: UUID) {
        defaults.set(agent, forKey: Self.key(server))
    }

    public func forget(server: UUID) { defaults.removeObject(forKey: Self.key(server)) }

    /// The agent to open: the last one while `tree` holds it, else the first row of the list,
    /// where the pinned agents are on top. A tree from the cache can lack the last one, so the
    /// first row waits until the tree `isCurrent`.
    public func choice(
        server: UUID, in tree: AgentTree, isCurrent: Bool, rows: [AgentRow]
    ) -> String? {
        if let last = defaults.string(forKey: Self.key(server)), tree.agent(last) != nil { return last }
        return isCurrent ? rows.first?.id : nil
    }

    /// Whether the open agent was closed while this app was not connected: a `tree` that is not
    /// current held it, and the current one does not. One that is closed while the app watches
    /// stays open, because someone may be reading it. Call this at every change.
    public func isGone(_ agent: String?, from tree: AgentTree, isCurrent: Bool) -> Bool {
        let isListed = agent.map { tree.agent($0) != nil } ?? false
        guard isCurrent else {
            if isListed { openWhileAway = agent }
            return false
        }
        defer { openWhileAway = nil }
        return !isListed && agent != nil && agent == openWhileAway
    }

    private static func key(_ server: UUID) -> String { "lastAgent.\(server.uuidString)" }
}
