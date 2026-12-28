import Foundation
import RafikiSDK
import Testing

@testable import RafikiKit

@Suite @MainActor struct PinnedAgentsTests {
    private let server = UUID()

    private func tree(_ agents: [(String, String)]) -> AgentTree {
        var tree = AgentTree()
        tree.seed(
            agents.map { id, parent in
                .with {
                    $0.childID = id
                    $0.name = id
                    $0.parentChildID = parent
                    $0.status = "idle"
                }
            })
        return tree
    }

    private var family: AgentTree {
        tree([("a", ""), ("a1", "a"), ("a2", "a"), ("b", ""), ("c", ""), ("d", "")])
    }

    private func defaults() -> UserDefaults { UserDefaults(suiteName: "pins.\(UUID())")! }

    @Test func pinnedAgentsLeaveTheRestOfTheTree() {
        let (pinned, rest) = family.rows(expanded: ["a"], pinned: ["c", "a", "gone"])
        #expect(pinned.map(\.id) == ["c", "a", "a1", "a2"])
        #expect(pinned.map(\.depth) == [0, 0, 1, 1])
        #expect(rest.map(\.id) == ["b", "d"])
    }

    @Test func aServerOpensAtItsLastAgentOrAtTheTopOfItsList() {
        let last = LastAgents(defaults: defaults())
        let tree = family
        let (pinned, rest) = tree.rows(expanded: nil, pinned: ["c"])
        func choice(_ isCurrent: Bool = true, rows: [AgentRow]? = nil) -> String? {
            last.choice(server: server, in: tree, isCurrent: isCurrent, rows: rows ?? pinned + rest)
        }
        #expect(choice() == "c")
        #expect(choice(rows: rest) == "a" && choice(rows: []) == nil)
        last.remember("a2", server: server)
        #expect(choice() == "a2" && choice(false) == "a2")
        #expect(last.choice(server: UUID(), in: tree, isCurrent: true, rows: rest) == "a")
        last.remember("gone", server: server)
        #expect(choice() == "c" && choice(false) == nil)
        last.remember("b", server: server)
        last.forget(server: server)
        #expect(choice() == "c")
    }

    @Test func onlyAnAgentClosedWhileTheAppWasAwayIsGone() {
        let last = LastAgents(defaults: defaults())
        let after = tree([("b", "")])
        // Closed while away.
        #expect(!last.isGone("a", from: family, isCurrent: false))
        #expect(!last.isGone("a", from: after, isCurrent: false))
        #expect(last.isGone("a", from: after, isCurrent: true))
        #expect(!last.isGone("a", from: after, isCurrent: true))
        // Closed while the app watches.
        #expect(!last.isGone("a", from: family, isCurrent: false))
        #expect(!last.isGone("a", from: family, isCurrent: true))
        #expect(!last.isGone("a", from: after, isCurrent: true))
        // A new one that the list does not have yet, and none.
        #expect(!last.isGone("b", from: family, isCurrent: false))
        #expect(!last.isGone("new", from: after, isCurrent: true))
        #expect(!last.isGone(nil, from: after, isCurrent: true))
    }

    @Test func aPinnedSubagentStandsAlone() {
        let (pinned, rest) = family.rows(expanded: nil, pinned: ["a2", "a"])
        #expect(pinned.map(\.id) == ["a2", "a", "a1"])
        #expect(pinned.map(\.depth) == [0, 0, 1])
        #expect(pinned[1].childCount == 1)
        #expect(rest.map(\.id) == ["b", "c", "d"])
        let below = family.rows(expanded: nil, pinned: ["a1"])
        #expect(below.pinned.map(\.id) == ["a1"] && below.rest.map(\.id) == ["a", "a2", "b", "c", "d"])
    }

    @Test func pinsAreKeptPerServer() {
        let defaults = defaults()
        let pins = PinnedAgents(defaults: defaults)
        pins.toggle("b", server: server)
        pins.toggle("gone", server: server)
        pins.toggle("a", server: server)
        #expect(pins.shown(server: server, in: family) == ["b", "a"])
        #expect(pins.shown(server: UUID(), in: family).isEmpty)
        let again = PinnedAgents(defaults: defaults)
        #expect(again.isPinned("gone", server: server))
        again.toggle("b", server: server)
        #expect(again.shown(server: server, in: family) == ["a"])
        again.forget(server: server)
        #expect(PinnedAgents(defaults: defaults).shown(server: server, in: family).isEmpty)
    }

    /// Rows are a, a1, a2, b, c.
    @Test(arguments: [
        (0, 4, ["b", "a", "c"]), (0, 5, ["b", "c", "a"]), (0, 2, ["a", "b", "c"]),
        (0, 3, ["a", "b", "c"]), (4, 0, ["c", "a", "b"]), (4, 2, ["a", "c", "b"]),
        (4, 3, ["a", "c", "b"]), (3, 5, ["a", "c", "b"]), (1, 5, ["a", "b", "c"]),
        (3, 4, ["a", "b", "c"]), (3, 3, ["a", "b", "c"]),
    ])
    func aDragMovesOneAgentWithWhatIsBelowIt(from: Int, to: Int, order: [String]) {
        let pins = PinnedAgents(defaults: defaults())
        for id in ["a", "b", "c"] { pins.toggle(id, server: server) }
        let rows = family.rows(expanded: ["a"], pinned: ["a", "b", "c"]).pinned
        #expect(rows.map(\.id) == ["a", "a1", "a2", "b", "c"])
        pins.move(row: from, to: to, rows: rows, server: server)
        #expect(pins.shown(server: server, in: family) == order)
    }

    @Test func aDragKeepsPinsThatAreNotShown() {
        let pins = PinnedAgents(defaults: defaults())
        for id in ["gone", "a", "b"] { pins.toggle(id, server: server) }
        let rows = family.rows(expanded: [], pinned: pins.shown(server: server, in: family)).pinned
        pins.move(row: 0, to: 2, rows: rows, server: server)
        #expect(pins.shown(server: server, in: family) == ["b", "a"])
        #expect(pins.isPinned("gone", server: server))
    }
}
