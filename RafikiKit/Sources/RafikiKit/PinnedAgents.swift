import Foundation
import Observation

/// The agents the operator keeps on top of the list, in the operator's order, for each server.
@MainActor @Observable
public final class PinnedAgents {
    /// How many pinned agents have a shortcut: Command with 1 to 9.
    public static let shortcutCount = 9

    private var ids: [UUID: [String]] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The pinned agents that `tree` holds. A pin of an agent it does not hold is kept, because
    /// the tree can be from the cache or still loading.
    public func shown(server: UUID, in tree: AgentTree) -> [String] {
        stored(server).filter { tree.agent($0) != nil }
    }

    public func isPinned(_ id: String, server: UUID) -> Bool {
        stored(server).contains(id)
    }

    /// Pins the agent below the others, or takes its pin away.
    public func toggle(_ id: String, server: UUID) {
        var list = stored(server)
        if let index = list.firstIndex(of: id) {
            list.remove(at: index)
        } else {
            list.append(id)
        }
        save(list, server: server)
    }

    /// Gives the pin of an agent to the one that took its place.
    public func replace(_ id: String, with other: String, server: UUID) {
        let list = stored(server)
        guard list.contains(id) else { return }
        save(list.map { $0 == id ? other : $0 }, server: server)
    }

    /// Moves a pinned agent after a drag in the list. `rows` are the pinned rows as drawn, with
    /// the agents below them, and `destination` is the row it was dropped in front of.
    public func move(row source: Int, to destination: Int, rows: [AgentRow], server: UUID) {
        guard rows.indices.contains(source), rows[source].depth == 0 else { return }
        let id = rows[source].id
        let next = rows[min(max(destination, 0), rows.count)...]
            .first { $0.depth == 0 && $0.id != id }?.id
        // Dropped among the rows below itself: it stays where it is.
        let end = rows[(source + 1)...].firstIndex { $0.depth == 0 } ?? rows.count
        guard destination < source || destination > end else { return }
        var list = stored(server).filter { $0 != id }
        if let next, let index = list.firstIndex(of: next) {
            list.insert(id, at: index)
        } else if let last = rows.last(where: { $0.depth == 0 && $0.id != id })?.id,
            let index = list.firstIndex(of: last)
        {
            list.insert(id, at: index + 1)
        } else {
            list.append(id)
        }
        save(list, server: server)
    }

    /// Forgets the pins of a server that is removed.
    public func forget(server: UUID) {
        ids[server] = []
        defaults.removeObject(forKey: Self.key(server))
    }

    private func stored(_ server: UUID) -> [String] {
        ids[server] ?? defaults.stringArray(forKey: Self.key(server)) ?? []
    }

    private func save(_ list: [String], server: UUID) {
        ids[server] = list
        defaults.set(list, forKey: Self.key(server))
    }

    private static func key(_ server: UUID) -> String { "pinnedAgents.\(server.uuidString)" }
}
