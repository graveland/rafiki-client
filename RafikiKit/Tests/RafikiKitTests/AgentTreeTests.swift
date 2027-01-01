import Foundation
import RafikiSDK
import Testing

@testable import RafikiKit

private func summary(
    _ id: String,
    _ name: String = "",
    parent: String = "",
    status: String = "idle",
    latest: Int32? = nil,
    displayState: String = "",
    waitingOn: String = "",
    message: String = "",
    kind: String = "",
    cwd: String = "",
    model: String = "",
    cost: Double? = nil,
    native: Bool = false,
    overheadTokens: Int64? = nil,
    overheadWarning: String = ""
) -> Rafiki_V1_ChildSummary {
    var value = Rafiki_V1_ChildSummary()
    value.childID = id
    value.name = name
    value.parentChildID = parent
    value.status = status
    value.displayState = displayState
    value.waitingOn = waitingOn
    value.displayMsg = message
    value.kind = kind
    value.cwd = cwd
    value.model = model
    if let latest { value.latestOrdinal = latest }
    if let cost { value.costUsd = cost }
    if native { value.labels = ["rafiki/native-subagent": "1"] }
    if let overheadTokens { value.contextOverheadTokens = overheadTokens }
    value.contextOverheadWarning = overheadWarning
    return value
}

private func spawned(
    _ id: String, parent: String = "", name: String = "", kind: String = "",
    ordinal: Int32? = nil, adopted: [String] = []
) -> Rafiki_V1_Event {
    var event = Rafiki_V1_Event()
    event.childID = id
    if let ordinal { event.ordinal = ordinal }
    var payload = Rafiki_V1_ChildSpawned()
    payload.childID = id
    payload.parentID = parent
    payload.name = name
    payload.kind = kind
    payload.adoptedChildIds = adopted
    event.payload = .childSpawned(payload)
    return event
}

private func statusEvent(_ id: String, _ state: String, ordinal: Int32? = nil) -> Rafiki_V1_Event {
    var event = Rafiki_V1_Event()
    event.childID = id
    if let ordinal { event.ordinal = ordinal }
    var payload = Rafiki_V1_AgentStatus()
    payload.state = state
    event.payload = .agentStatus(payload)
    return event
}

private func operatorEvent(
    _ id: String, ordinal: Int32? = nil, displayState: String, waitingOn: String = "",
    message: String = ""
) -> Rafiki_V1_Event {
    var event = Rafiki_V1_Event()
    event.childID = id
    if let ordinal { event.ordinal = ordinal }
    var payload = Rafiki_V1_OperatorState()
    payload.displayState = displayState
    payload.waitingOn = waitingOn
    payload.msg = message
    event.payload = .operatorState(payload)
    return event
}

private func exitedEvent(_ id: String, ordinal: Int32? = nil) -> Rafiki_V1_Event {
    var event = Rafiki_V1_Event()
    event.childID = id
    if let ordinal { event.ordinal = ordinal }
    event.payload = .childExited(Rafiki_V1_ChildExited())
    return event
}

private func closedEvent(_ id: String, ordinal: Int32? = nil) -> Rafiki_V1_Event {
    var event = Rafiki_V1_Event()
    event.childID = id
    if let ordinal { event.ordinal = ordinal }
    event.payload = .childClosed(Rafiki_V1_ChildClosed())
    return event
}

private func renamedEvent(_ id: String, _ name: String, ordinal: Int32? = nil) -> Rafiki_V1_Event {
    var event = Rafiki_V1_Event()
    event.childID = id
    if let ordinal { event.ordinal = ordinal }
    var payload = Rafiki_V1_ChildRenamed()
    payload.name = name
    event.payload = .childRenamed(payload)
    return event
}

private func turnEnd(_ id: String, ordinal: Int32? = nil, cost: Double? = nil) -> Rafiki_V1_Event {
    var event = Rafiki_V1_Event()
    event.childID = id
    if let ordinal { event.ordinal = ordinal }
    var payload = Rafiki_V1_TurnEnd()
    if let cost { payload.costUsd = cost }
    event.payload = .turnEnd(payload)
    return event
}

private func ids(_ rows: [AgentRow]) -> [String] {
    rows.map(\.id)
}

@Suite struct AgentTreeTests {
    @Test func seedingKeepsExitedAgentsMarkedExited() {
        var tree = AgentTree()
        tree.seed([
            summary("c_live", "coordinator", status: "idle", latest: 3),
            summary("c_dead", "old worker", status: "exited", latest: 99),
        ])
        #expect(tree.rows(expanded: nil).count == 2)
        #expect(tree.agent("c_dead")?.display == .exited)
        #expect(tree.agent("c_dead")?.status == "exited")
        #expect(tree.agent("c_live")?.display == .idle)
    }

    @Test func seedingPopulatesTheAgentsFields() {
        var tree = AgentTree()
        tree.seed([
            summary(
                "c1", "worker", parent: "c_root", status: "streaming", latest: 4,
                displayState: "working", kind: "claude", cwd: "/work/one", model: "m/x",
                native: true)
        ])
        let agent = tree.agent("c1")
        #expect(agent?.name == "worker")
        #expect(agent?.kind == "claude")
        #expect(agent?.cwd == "/work/one")
        #expect(agent?.model == "m/x")
        #expect(agent?.parentID == "c_root")
        #expect(agent?.isNative == true)
        #expect(agent?.display == .working)

        tree.seed([summary("c1", "worker", kind: "fundi", cwd: "/work/two")])
        #expect(tree.agent("c1")?.cwd == "/work/two")
        #expect(tree.agent("c1")?.kind == "fundi")
        #expect(tree.agent("c1")?.isNative == false)
    }

    @Test func aNamelessAgentUsesItsIdAsTitle() {
        var tree = AgentTree()
        tree.seed([summary("c_named", "", status: "idle")])
        #expect(tree.agent("c_named")?.title == "c_named")
        tree.seed([summary("c_named", "scout", status: "idle")])
        #expect(tree.agent("c_named")?.title == "scout")
    }

    @Test func childSpawnedAddsAnAgentCarryingItsKind() {
        var tree = AgentTree()
        tree.seed([summary("c_root", "coordinator", status: "idle", latest: 0)])
        #expect(
            tree.apply(spawned("c_kid", parent: "c_root", name: "scout", kind: "fundi", ordinal: 0)) == false)
        #expect(tree.rows(expanded: nil).count == 2)
        #expect(tree.agent("c_kid")?.parentID == "c_root")
        #expect(tree.agent("c_kid")?.name == "scout")
        #expect(tree.agent("c_kid")?.kind == "fundi")
        #expect(tree.agent("c_kid")?.status == "spawning")
        #expect(tree.agent("c_kid")?.display == .working)

        tree.apply(spawned("c_kid", parent: "c_root", name: "scout", ordinal: 1))
        #expect(tree.agent("c_kid")?.kind == "fundi")

        tree.apply(spawned("c_kid2", name: "worker", ordinal: 2))
        #expect(tree.agent("c_kid2")?.kind == "")
        tree.apply(spawned("c_kid2", name: "worker", kind: "claude", ordinal: 3))
        #expect(tree.agent("c_kid2")?.kind == "claude")
    }

    @Test func aSpawnAdoptionReparentsTheAdoptedChildAndAsksForARelist() {
        var tree = AgentTree()
        tree.apply(spawned("source", name: "source", ordinal: 0))
        tree.apply(spawned("worker", parent: "source", name: "worker", ordinal: 0))
        tree.apply(spawned("grandchild", parent: "worker", name: "grandchild", ordinal: 0))
        tree.apply(exitedEvent("worker", ordinal: 1))
        #expect(
            tree.apply(
                spawned("continuation", name: "continuation", ordinal: 0, adopted: ["worker"]))
                == true)
        let worker = tree.agent("worker")
        #expect(worker?.parentID == "continuation")
        #expect(worker?.display == .exited)
        #expect(tree.agent("grandchild")?.parentID == "worker")
    }

    @Test func childClosedAsksForARelistAndKeepsTheRowUntilTheAnswer() {
        var tree = AgentTree()
        tree.seed([summary("c1", "worker", status: "idle", latest: 1)])
        #expect(tree.apply(closedEvent("c1", ordinal: 2)) == true)
        #expect(tree.agent("c1") != nil)
    }

    @Test func anEventForAnUnknownAgentAsksForARelist() {
        var tree = AgentTree()
        #expect(tree.apply(statusEvent("c_ghost", "idle", ordinal: 1)) == true)
        #expect(tree.apply(exitedEvent("c_ghost2", ordinal: 1)) == true)
        #expect(tree.apply(closedEvent("c_ghost3", ordinal: 1)) == true)
        #expect(tree.rows(expanded: nil).isEmpty)
    }

    @Test func aReconcileNeverRewritesAStatusNewerThanIt() {
        var tree = AgentTree()
        tree.seed([summary("c_1", "worker", status: "idle", latest: 1)])
        tree.apply(exitedEvent("c_1", ordinal: 2))
        tree.reconcile([summary("c_1", "worker", status: "idle", latest: 1)])
        #expect(tree.agent("c_1")?.display == .exited)
        #expect(tree.agent("c_1")?.status == "exited")
    }

    @Test func aReconcileInstallsAnUnknownAgent() {
        var tree = AgentTree()
        tree.seed([summary("c_1", "worker", status: "idle", latest: 1)])
        tree.reconcile([
            summary("c_1", "worker", status: "idle", latest: 1),
            summary("c_2", "newcomer", status: "streaming", latest: 4),
        ])
        #expect(tree.agent("c_2")?.status == "streaming")
        #expect(tree.agent("c_2")?.display == .working)
    }

    @Test func seedingRetiresAgentsTheDaemonNoLongerLists() {
        var tree = AgentTree()
        tree.seed([
            summary("c_keep", "kept", status: "idle", latest: 1),
            summary("c_gone", "closed elsewhere", status: "exited", latest: 2),
        ])
        tree.seed([summary("c_keep", "kept", status: "idle", latest: 1)])
        #expect(tree.agent("c_gone") == nil)
        #expect(tree.agent("c_keep") != nil)
        #expect(tree.rows(expanded: nil).count == 1)
    }

    @Test func seedingKeepsAnExitedAgentTheDaemonStillLists() {
        var tree = AgentTree()
        let summaries = [
            summary("c_live", "coordinator", status: "idle", latest: 1),
            summary("c_dead", "old worker", status: "exited", latest: 9),
        ]
        tree.seed(summaries)
        tree.seed(summaries)
        #expect(tree.agent("c_dead")?.display == .exited)
    }

    @Test func aSnapshotOlderThanAnEventDoesNotUndoIt() {
        var tree = AgentTree()
        tree.seed([summary("c_1", "worker", status: "idle", latest: 5)])
        #expect(tree.apply(statusEvent("c_1", "streaming", ordinal: 6)) == false)
        #expect(tree.agent("c_1")?.display == .working)
        tree.reconcile([
            summary("c_1", "worker", status: "idle", latest: 5, displayState: "idle")
        ])
        #expect(tree.agent("c_1")?.status == "streaming")
        #expect(tree.agent("c_1")?.display == .working)
    }

    @Test func aSnapshotAtOrAboveItWins() {
        var tree = AgentTree()
        tree.seed([summary("c_1", "worker", status: "idle", latest: 5)])
        tree.apply(statusEvent("c_1", "streaming", ordinal: 6))
        tree.reconcile([
            summary("c_1", "worker", status: "idle", latest: 6, displayState: "idle")
        ])
        #expect(tree.agent("c_1")?.status == "idle")
        #expect(tree.agent("c_1")?.display == .idle)
    }

    @Test func aTurnCountedInTheSnapshotIsNotAddedAgain() {
        var tree = AgentTree()
        tree.seed([summary("c_1", "worker", status: "idle", latest: 5, cost: 1.0)])
        #expect(tree.agent("c_1")?.costUSD == 1.0)
        tree.apply(turnEnd("c_1", ordinal: 5, cost: 1.0))
        #expect(tree.agent("c_1")?.costUSD == 1.0)
        tree.apply(turnEnd("c_1", ordinal: 6, cost: 0.5))
        #expect(tree.agent("c_1")?.costUSD == 1.5)
    }

    @Test func aMissingCostStaysUnknown() {
        var tree = AgentTree()
        tree.seed([summary("c_1", "worker", status: "idle", latest: 3)])
        #expect(tree.agent("c_1")?.costUSD == nil)
        tree.apply(turnEnd("c_1", ordinal: 4))
        #expect(tree.agent("c_1")?.costUSD == nil)
        tree.apply(turnEnd("c_1", ordinal: 5, cost: 0.25))
        #expect(tree.agent("c_1")?.costUSD == 0.25)
    }

    @Test func turnCostsSumAndADuplicateIsNotAddedTwice() {
        var tree = AgentTree()
        tree.apply(spawned("c1", name: "root", ordinal: 0))
        tree.apply(turnEnd("c1", ordinal: 0, cost: 0.25))
        tree.apply(turnEnd("c1", ordinal: 1, cost: 0.75))
        #expect(tree.agent("c1")?.costUSD == 1.0)
        tree.apply(turnEnd("c1", ordinal: 7, cost: 0.5))
        tree.apply(turnEnd("c1", ordinal: 7, cost: 0.5))
        #expect(tree.agent("c1")?.costUSD == 1.5)
    }

    @Test func applyIgnoresAnOlderStatusArrivingAfterANewerOne() {
        var tree = AgentTree()
        tree.apply(spawned("c1", name: "root", ordinal: 0))
        tree.apply(statusEvent("c1", "idle", ordinal: 5))
        tree.apply(statusEvent("c1", "streaming", ordinal: 2))
        #expect(tree.agent("c1")?.status == "idle")
    }

    @Test func anOrdinalLessStatusEventIsApplied() {
        var tree = AgentTree()
        tree.apply(spawned("c1", name: "root", ordinal: 0))
        tree.apply(statusEvent("c1", "idle"))
        #expect(tree.agent("c1")?.status == "idle")
        #expect(tree.agent("c1")?.display == .idle)
    }

    @Test func applyChildRenamedSetsTheNameAndIgnoresAStaleOne() {
        var tree = AgentTree()
        tree.apply(spawned("c1", name: "root", ordinal: 0))
        tree.apply(renamedEvent("c1", "new", ordinal: 5))
        tree.apply(renamedEvent("c1", "older", ordinal: 2))
        #expect(tree.agent("c1")?.name == "new")
    }

    @Test func applyIgnoresAStaleStatusArrivingAfterAnExit() {
        var tree = AgentTree()
        tree.apply(spawned("c1", name: "root", ordinal: 0))
        tree.apply(exitedEvent("c1", ordinal: 10))
        tree.apply(statusEvent("c1", "tool_running", ordinal: 3))
        #expect(tree.agent("c1")?.display == .exited)
        #expect(tree.agent("c1")?.status == "exited")
    }

    @Test func aResumedAgentLeavesExited() {
        var tree = AgentTree()
        tree.seed([
            summary("c1", "w", status: "exited", latest: 10, displayState: "exited")
        ])
        #expect(tree.agent("c1")?.display == .exited)
        tree.apply(statusEvent("c1", "idle", ordinal: 11))
        #expect(tree.agent("c1")?.display == .idle)
        #expect(tree.agent("c1")?.status == "idle")
        #expect(tree.agent("c1")?.waitingOn == "")
    }

    @Test func displayStateRulesTheDisplayUnlessAnExitWins() {
        var tree = AgentTree()
        tree.seed([
            summary("w", "w", status: "idle", latest: 1, displayState: "working"),
            summary("f", "f", status: "idle", latest: 1, displayState: "failed"),
            summary("x", "x", status: "exited", latest: 1, displayState: "working"),
            summary("u", "u", status: "streaming", latest: 1, displayState: "something-new"),
            summary("empty", "empty", status: "", latest: 1),
            summary("idle", "idle", status: "idle", latest: 1),
        ])
        #expect(tree.agent("w")?.display == .working)
        #expect(tree.agent("f")?.display == .failed)
        #expect(tree.agent("x")?.display == .exited)
        #expect(tree.agent("u")?.display == .working)
        #expect(tree.agent("empty")?.display == .idle)
        #expect(tree.agent("idle")?.display == .idle)
    }

    @Test func operatorStateUpdatesTheDisplayAndClearsWaitingWhenNotWaiting() {
        var tree = AgentTree()
        tree.seed([summary("c1", "w", status: "streaming", latest: 1)])
        tree.apply(
            operatorEvent("c1", ordinal: 2, displayState: "waiting", waitingOn: "question", message: "ask"))
        #expect(tree.agent("c1")?.display == .waiting)
        #expect(tree.agent("c1")?.waitingOn == "question")
        #expect(tree.agent("c1")?.needsOperator == true)
        #expect(tree.agent("c1")?.message == "ask")
        tree.apply(operatorEvent("c1", ordinal: 3, displayState: "working"))
        #expect(tree.agent("c1")?.display == .working)
        #expect(tree.agent("c1")?.waitingOn == "")
        #expect(tree.agent("c1")?.needsOperator == false)
        #expect(tree.agent("c1")?.message == "")
    }

    @Test func needsOperatorOnlyForOperatorAndQuestion() {
        var tree = AgentTree()
        tree.seed([
            summary("op", "op", status: "idle", latest: 1, displayState: "waiting", waitingOn: "operator"),
            summary("q", "q", status: "idle", latest: 1, displayState: "waiting", waitingOn: "question"),
            summary("job", "job", status: "idle", latest: 1, displayState: "waiting", waitingOn: "job"),
        ])
        #expect(tree.agent("op")?.needsOperator == true)
        #expect(tree.agent("q")?.needsOperator == true)
        #expect(tree.agent("job")?.needsOperator == false)
    }

    @Test func theTopLevelSortsByTitleWhateverTheState() {
        var tree = AgentTree()
        tree.seed([
            summary("c_a", "alpha", status: "idle", latest: 1, displayState: "idle"),
            summary("c_b", "bravo", status: "streaming", latest: 1, displayState: "working"),
            summary("c_c", "charlie", status: "idle", latest: 1, displayState: "failed"),
            summary("c_d", "delta", status: "exited", latest: 1),
        ])
        #expect(ids(tree.rows(expanded: nil)) == ["c_a", "c_b", "c_c", "c_d"])
        tree.apply(operatorEvent("c_b", ordinal: 2, displayState: "idle"))
        tree.apply(operatorEvent("c_c", ordinal: 2, displayState: "working"))
        #expect(ids(tree.rows(expanded: nil)) == ["c_a", "c_b", "c_c", "c_d"])
    }

    @Test func orderBelowTheTopIsByNeed() {
        var tree = AgentTree()
        tree.seed([
            summary("root", "root", status: "idle", latest: 1),
            summary(
                "op", "zz_op", parent: "root", status: "idle", latest: 1,
                displayState: "waiting", waitingOn: "operator"),
            summary(
                "q", "zz_q", parent: "root", status: "idle", latest: 1,
                displayState: "waiting", waitingOn: "question"),
            summary(
                "work", "yy_work", parent: "root", status: "streaming", latest: 1,
                displayState: "working"),
            summary(
                "other", "xx_other", parent: "root", status: "idle", latest: 1,
                displayState: "waiting", waitingOn: "job"),
            summary(
                "fail", "ww_fail", parent: "root", status: "idle", latest: 1,
                displayState: "failed"),
            summary(
                "idle", "vv_idle", parent: "root", status: "idle", latest: 1,
                displayState: "idle"),
            summary("exited", "uu_exited", parent: "root", status: "exited", latest: 1),
        ])
        #expect(
            ids(tree.rows(expanded: nil)) == ["root", "op", "q", "work", "other", "fail", "idle", "exited"])
    }

    @Test func displayOrderFallsBackToStatusWithoutADisplayState() {
        var tree = AgentTree()
        tree.seed([summary("c_root", "coordinator", status: "idle", latest: 0)])
        tree.apply(spawned("c_quiet", parent: "c_root", name: "alpha", ordinal: 0))
        tree.apply(spawned("c_starting", parent: "c_root", name: "bravo", ordinal: 0))
        tree.apply(statusEvent("c_quiet", "idle", ordinal: 1))
        #expect(ids(tree.rows(expanded: nil)) == ["c_root", "c_starting", "c_quiet"])
    }

    @Test func displayOrderIsParentThenChildren() {
        var tree = AgentTree()
        tree.seed([
            summary("c_root", "coordinator", status: "idle", latest: 0),
            summary("c_b", "builder", parent: "c_root", status: "idle", latest: 0),
            summary("c_a", "scout", parent: "c_root", status: "idle", latest: 0),
        ])
        let rows = tree.rows(expanded: nil)
        #expect(ids(rows) == ["c_root", "c_b", "c_a"])
        #expect(rows.map(\.depth) == [0, 1, 1])
        #expect(rows[0].childCount == 2)
        #expect(rows[1].childCount == 0)
    }

    @Test func anOrphanIsDrawnAtTheTop() {
        var tree = AgentTree()
        tree.seed([
            summary("root", "beta", status: "idle", latest: 1),
            summary("orphan", "alpha", parent: "missing", status: "working", latest: 1),
        ])
        let rows = tree.rows(expanded: nil)
        #expect(ids(rows) == ["orphan", "root"])
        #expect(rows.map(\.depth) == [0, 0])
    }

    @Test func aParentCycleDrawsEveryAgentOnce() {
        var tree = AgentTree()
        tree.seed([
            summary("a", "a", parent: "b", status: "idle", latest: 1),
            summary("b", "b", parent: "a", status: "idle", latest: 1),
            summary("c", "c", parent: "a", status: "idle", latest: 1),
            summary("self", "self", parent: "self", status: "idle", latest: 1),
        ])
        let rows = tree.rows(expanded: nil)
        #expect(rows.count == 4)
        #expect(Set(ids(rows)).count == 4)
        #expect(rows.first { $0.id == "a" }?.depth == 0)
        #expect(rows.first { $0.id == "b" }?.depth == 0)
        #expect(rows.first { $0.id == "self" }?.depth == 0)
        #expect(rows.first { $0.id == "c" }?.depth == 1)
    }

    @Test func exitedAgentsGoLastAtTheTopUnlessSomethingBelowStillRuns() {
        var tree = AgentTree()
        tree.seed([
            summary("a", "a", status: "exited", latest: 1),
            summary("b", "b", status: "exited", latest: 1),
            summary("b1", "b1", parent: "b", status: "exited", latest: 1),
            summary("b2", "b2", parent: "b1", status: "idle", latest: 1),
            summary("c", "c", status: "idle", latest: 1),
            summary("d", "d", status: "exited", latest: 1),
            summary("d1", "d1", parent: "d", status: "exited", latest: 1),
        ])
        #expect(ids(tree.rows(expanded: [])) == ["b", "c", "a", "d"])
    }

    @Test func hidingExitedAgentsKeepsWhatIsStillNeeded() {
        var tree = AgentTree()
        tree.seed([
            summary("live", "a"), summary("liveDone", "b", parent: "live", status: "exited"),
            summary("done", "c", status: "exited"),
            summary("doneBelow", "d", parent: "done", status: "exited"),
            summary("parent", "e", status: "exited"), summary("running", "f", parent: "parent"),
            summary("pinned", "g", status: "exited"), summary("open", "h", status: "exited"),
        ])
        let (pinned, rest) = tree.rows(
            expanded: nil, pinned: ["pinned"], hidingExited: true, selected: "open")
        #expect(pinned.map(\.id) == ["pinned"])
        #expect(Set(rest.map(\.id)) == ["live", "parent", "running", "open"])
        #expect(rest.first { $0.id == "live" }?.childCount == 0)
        #expect(tree.rows(expanded: nil).count == 8)
    }

    @Test func ancestorsAreNearestFirstAndSurviveACycle() {
        var tree = AgentTree()
        tree.seed([
            summary("root", "root"), summary("a", "a", parent: "root"),
            summary("b", "b", parent: "a"), summary("x", "x", parent: "y"),
            summary("y", "y", parent: "x"),
        ])
        #expect(tree.ancestors(of: "b") == ["a", "root"])
        #expect(tree.ancestors(of: "root").isEmpty)
        #expect(tree.ancestors(of: "x") == ["y"])
        #expect(tree.ancestors(of: "unknown").isEmpty)
    }

    @Test func childrenOfACollapsedAgentAreLeftOut() {
        var tree = AgentTree()
        tree.seed([
            summary("root", "root", status: "idle", latest: 1),
            summary("a", "a", parent: "root", status: "idle", latest: 1),
            summary("b", "b", parent: "a", status: "idle", latest: 1),
        ])
        #expect(ids(tree.rows(expanded: nil)) == ["root", "a", "b"])
        let collapsed = tree.rows(expanded: [])
        #expect(ids(collapsed) == ["root"])
        #expect(collapsed[0].childCount == 1)
        #expect(ids(tree.rows(expanded: ["root"])) == ["root", "a"])
        #expect(tree.descendants(of: "root").map(\.id) == ["a", "b"])
        #expect(tree.descendants(of: "b").isEmpty)
        #expect(tree.descendants(of: "unknown").isEmpty)
    }

    @Test func nativeSubagentsAreNotAStopsToTake() {
        var tree = AgentTree()
        tree.seed([
            summary("root", "root"), summary("task", "task", parent: "root", native: true),
            summary("a", "a", parent: "root"),
        ])
        #expect(Set(tree.descendants(of: "root").map(\.id)) == ["task", "a"])
        #expect(tree.subagents(of: "root").map(\.id) == ["a"])
    }

    @Test func cursorHoldsTheHighestOrdinalSeen() {
        var tree = AgentTree()
        tree.seed([
            summary("c1", "one", status: "idle", latest: 5),
            summary("c2", "two", status: "idle"),
        ])
        #expect(tree.cursor == ["c1": 5])
        tree.apply(statusEvent("c1", "streaming", ordinal: 7))
        tree.apply(statusEvent("c1", "idle", ordinal: 2))
        tree.apply(statusEvent("c_ghost", "idle", ordinal: 9))
        tree.apply(spawned("c_new", name: "new", ordinal: 3))
        #expect(tree.cursor == ["c1": 7, "c_new": 3])
    }

    private func turn(_ ordinal: Int32, _ tokens: Int64) -> Rafiki_V1_Event {
        .with {
            $0.childID = "a"
            $0.ordinal = ordinal
            $0.turnEnd.costUsd = 1
            $0.turnEnd.usage.inputTokens = 10
            $0.turnEnd.usage.cacheReadTokens = tokens - 15
            $0.turnEnd.usage.cacheWriteTokens = 5
        }
    }

    @Test func theLastCallGivesTheContextSize() {
        var tree = AgentTree()
        var row = summary("a", latest: 5)
        row.contextWindow = 1000
        tree.seed([row])
        #expect(tree.agent("a").flatMap(ContextUsage.init) == nil)
        // A past turn sets the size and adds no cost.
        tree.applyContext(turn(4, 300))
        #expect(tree.agent("a")?.contextTokens == 300)
        #expect(tree.agent("a")?.costUSD == nil)
        _ = tree.apply(turn(7, 500))
        tree.applyContext(turn(6, 400))
        #expect(tree.agent("a")?.contextTokens == 500)
        #expect(tree.agent("a").flatMap(ContextUsage.init)?.label == "50")
        _ = tree.apply(
            .with {
                $0.childID = "a"
                $0.ordinal = 8
                $0.compactionBoundary.trigger = "manual"
            })
        #expect(tree.agent("a")?.contextTokens == nil)
        tree.reconcile([row])
        _ = tree.apply(turn(9, 100))
        #expect(tree.agent("a")?.contextTokens == 100)
    }

    @Test(
        arguments: [
            (100_000, 200_000, nil, .normal), (160_000, 200_000, nil, .high),
            (180_000, 200_000, nil, .critical),
            (490_000, 1_000_000, nil, .normal), (500_000, 1_000_000, nil, .high),
            (400_000, 1_000_000, 0.4, .high), (700_000, 1_000_000, 0.8, .normal), (900_000, 0, nil, .normal),
        ] as [(Int64, Int64, Double?, ContextUsage.Level)])
    func theContextLevelFollowsTheDaemonsWarning(
        tokens: Int64, window: Int64, warning: Double?, level: ContextUsage.Level
    ) {
        #expect(ContextUsage(tokens: tokens, window: window, warning: warning).level == level)
    }

    @Test func contextTextNamesTokensWithoutAWindow() {
        let known = ContextUsage(tokens: 380_400, window: 1_000_000, warning: nil)
        #expect(known.label == "38" && known.detail == "380k of 1M tokens")
        #expect(ContextUsage(tokens: 38_000, window: 0, warning: nil).label == "38k")
    }

    @Test func aSummaryCarriesTheOverheadAndALaterOneClearsIt() {
        var tree = AgentTree()
        tree.seed([
            summary(
                "a", "worker", overheadTokens: 270_000,
                overheadWarning: "Overhead grew by 40k since the last turn.")
        ])
        #expect(tree.agent("a")?.contextOverheadTokens == 270_000)
        #expect(tree.agent("a")?.contextOverheadWarning == "Overhead grew by 40k since the last turn.")

        // A later list with no warning and no measurement clears both.
        tree.reconcile([summary("a", "worker")])
        #expect(tree.agent("a")?.contextOverheadTokens == nil)
        #expect(tree.agent("a")?.contextOverheadWarning == "")

        // A measured zero is not the same as no measurement.
        tree.reconcile([summary("a", "worker", overheadTokens: 0)])
        #expect(tree.agent("a")?.contextOverheadTokens == 0)
    }

    @Test func theRowShowsTheOverheadWarningAlone() {
        var tree = AgentTree()
        tree.seed([summary("a", "worker")])
        var agent = tree.agent("a")!
        agent.contextOverheadWarning = "Overhead grew by 40k since the last turn."
        for narrow in [false, true] {
            let shown = AgentRowContext.shown(for: agent, narrow: narrow)
            #expect(shown.overheadWarning == "Overhead grew by 40k since the last turn.")
            #expect(shown.level == nil)
        }
    }

    @Test func theRowShowsTheContextLevelAlone() {
        var tree = AgentTree()
        tree.seed([summary("a", "worker")])
        var agent = tree.agent("a")!
        agent.contextTokens = 600_000
        agent.contextWindow = 1_000_000
        for narrow in [false, true] {
            let shown = AgentRowContext.shown(for: agent, narrow: narrow)
            #expect(shown.overheadWarning == nil)
            #expect(shown.level == .high)
        }
    }

    @Test func aNarrowRowKeepsTheContextLevelWhenBothApply() {
        var tree = AgentTree()
        tree.seed([summary("a", "worker")])
        var agent = tree.agent("a")!
        agent.contextTokens = 900_000
        agent.contextWindow = 1_000_000
        agent.contextOverheadWarning = "Overhead grew by 40k since the last turn."

        let wide = AgentRowContext.shown(for: agent, narrow: false)
        #expect(wide.overheadWarning == "Overhead grew by 40k since the last turn.")
        #expect(wide.level == .critical)

        let narrow = AgentRowContext.shown(for: agent, narrow: true)
        #expect(narrow.overheadWarning == nil)
        #expect(narrow.level == .critical)
    }

    @Test func anExitedAgentShowsNoContextLevel() {
        var tree = AgentTree()
        tree.seed([summary("a", "worker", status: "exited", displayState: "exited")])
        var agent = tree.agent("a")!
        agent.contextTokens = 900_000
        agent.contextWindow = 1_000_000
        agent.contextOverheadWarning = "Overhead grew by 40k since the last turn."
        let shown = AgentRowContext.shown(for: agent, narrow: false)
        #expect(shown.level == nil)
        #expect(shown.overheadWarning == "Overhead grew by 40k since the last turn.")
    }

    @Test func theOverheadWarningChangesNoOrderOrState() {
        func rows(warning: String) -> [String] {
            var tree = AgentTree()
            tree.seed([
                summary("b", "beta", overheadWarning: warning),
                summary("a", "alpha"),
            ])
            #expect(tree.agent("b")?.display == .idle && tree.agent("b")?.status == "idle")
            return tree.rows(expanded: nil).map(\.id)
        }
        #expect(rows(warning: "Overhead grew by 40k since the last turn.") == rows(warning: ""))
    }

    @Test func aProtectedAgentIsReadFromItsLabelAndKeptOutOfTheSweep() {
        var tree = AgentTree()
        var protected = summary("kept", "kept", status: "exited")
        protected.labels["rafiki/close-protection"] = "1"
        var unprotected = summary("gone", "gone", status: "exited")
        unprotected.labels["rafiki/close-protection"] = "0"
        tree.seed([protected, unprotected])
        #expect(tree.agent("kept")?.isCloseProtected == true)
        #expect(tree.agent("gone")?.isCloseProtected == false)
        #expect(tree.closableExited().map(\.id) == ["gone"])
    }

    @Test func aFleetCloseCountsOnlyExitedAgentsThatAreNotNative() {
        var tree = AgentTree()
        tree.seed([
            summary("idle", "alpha", status: "idle"),
            summary("done", "beta", status: "exited"),
            summary("native", "sub", parent: "idle", status: "exited", native: true),
            summary("child", "sub2", parent: "idle", status: "exited"),
        ])
        #expect(Set(tree.closableExited().map(\.id)) == ["done", "child"])
    }
}
