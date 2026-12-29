import Foundation
import RafikiSDK
import SwiftProtobuf
import Synchronization
import Testing

@testable import RafikiKit

private let coordinator = "c_01MAZ2K7KXZ125JS85D5XQHQMN"
private let ownList = TaskLedger.scope(ofAgent: coordinator)

private func row(
    _ handle: String, _ status: String = "pending", _ text: String = "", assignee: String = "",
    waitsFor: [String] = [], scope: String = ownList
) -> Rafiki_V1_TaskRow {
    .with {
        $0.scope = scope
        $0.handle = handle
        $0.status = status
        $0.content = text.isEmpty ? "Task \(handle)" : text
        $0.activeForm = "Doing \(handle)"
        $0.assignee = assignee
        $0.blockedBy = waitsFor
    }
}

private func people(_ states: [String: String], isComplete: Bool = true) -> TaskPeople {
    var tree = AgentTree()
    tree.seed(
        [
            .with {
                $0.childID = coordinator
                $0.name = "coord"
                $0.displayState = "working"
            }
        ]
            + states.map { id, state in
                .with {
                    $0.childID = id
                    $0.name = "worker \(id)"
                    $0.parentChildID = coordinator
                    $0.displayState = state
                    $0.status = state == "exited" ? "exited" : "idle"
                }
            })
    return TaskPeople(tree: tree, isComplete: isComplete)
}

@Suite struct TaskListTests {
    private func standing(
        _ rows: [Rafiki_V1_TaskRow], _ handle: String, _ people: TaskPeople, scope: String = ownList
    ) throws -> TaskStanding {
        let list = TaskList(scope: scope, rows: rows)
        return list.standing(of: try #require(list[handle]), people: people)
    }

    @Test func tasksAreInTheOrderOfTheirNumbersAndOfOneListOnly() {
        let list = TaskList(
            scope: ownList,
            rows: [row("10"), row("2.10"), row("2"), row("2.9"), row("1", scope: "projects.other")])
        #expect(list.tasks.map(\.handle) == ["2", "2.9", "2.10", "10"])
        #expect(list["2.9"]?.depth == 1)
    }

    @Test func aTaskWaitsUntilEveryBlockerIsCompletedOrDropped() throws {
        let nobody = people([:])
        let task = row("3", waitsFor: ["1", "2"])
        for (state, expected) in [
            ("completed", TaskStanding.ready), ("dropped", .ready), ("failed", .waiting),
            ("in_progress", .waiting),
        ] {
            #expect(try standing([row("1", "completed"), row("2", state), task], "3", nobody) == expected)
        }
        let list = TaskList(scope: ownList, rows: [row("1"), row("2"), task])
        #expect(list.blockers(of: list["3"]!).map(\.handle) == ["1", "2"])
        #expect(list.waiting(for: list["1"]!).map(\.handle) == ["3"])
    }

    @Test func aPendingTaskWithAWorkerIsAssignedUntilTheWorkerStops() throws {
        let rows = [row("1", assignee: "c_w")]
        for (state, expected) in [
            ("working", TaskStanding.assigned), ("waiting", .assigned), ("idle", .abandoned),
            ("failed", .abandoned), ("exited", .abandoned),
        ] {
            #expect(try standing(rows, "1", people(["c_w": state])) == expected, "\(state)")
        }
        #expect(try standing(rows, "1", people([:])) == .abandoned)
        #expect(try standing(rows, "1", people([:], isComplete: false)) == .assigned)
        #expect(try standing([row("1", "completed", assignee: "c_w")], "1", people([:])) == .completed)
    }

    @Test func anIdleAgentCanComeBackToATaskItTookFromASharedList() throws {
        let rows = [row("1", "in_progress", assignee: "c_w", scope: "projects.rafiki")]
        #expect(
            try standing(rows, "1", people(["c_w": "idle"]), scope: "projects.rafiki") == .inProgress)
        #expect(
            try standing(rows, "1", people(["c_w": "exited"]), scope: "projects.rafiki") == .abandoned)
    }

    @Test func ownersAreToldApart() {
        func owner(_ id: String, _ people: TaskPeople) -> TaskOwner {
            TaskOwner(TaskEntry(row("1", assignee: id)), people: people)
        }
        let known = people(["c_w": "working"])
        #expect(owner("", known) == .nobody)
        #expect(owner("user:sam", known) == .person("sam"))
        #expect(owner("c_w", known) == .agent(known.agent("c_w")!))
        #expect(owner("c_x", known) == .unknownAgent(id: "c_x", isGone: true))
    }

    @Test func theSummaryNamesTheTaskThatIsWorkedOn() {
        let all = people(["c_w": "working"])
        func summary(_ rows: [Rafiki_V1_TaskRow]) -> String? {
            TaskList(scope: ownList, rows: rows).summary(people: all)
        }
        #expect(summary([]) == nil)
        #expect(summary([row("1", "completed"), row("2", "failed"), row("3", "dropped")]) == nil)
        #expect(
            summary([row("1", "completed"), row("2"), row("3", assignee: "c_w"), row("4", "dropped")])
                == "Tasks 1 of 3 \u{00B7} Task 3")
        // A heading stays in progress as long as a task below it is.
        #expect(
            summary([row("1", "in_progress"), row("1.1", "completed"), row("1.2", "in_progress")])
                == "Tasks 1 of 3 \u{00B7} Doing 1.2")
        #expect(summary([row("1", waitsFor: ["2"]), row("2", "blocked")]) == "Tasks 0 of 2 \u{00B7} Task 1")
    }

    private func ledger(_ scope: String, _ counts: [String: Int32]) -> TaskLedger {
        TaskLedger(
            .with {
                $0.scope = scope
                $0.counts = counts
            })
    }

    @Test func aListIsNamedAndDatedByItsScope() throws {
        let all = people([:])
        let own = ledger(ownList, ["completed": 3, "pending": 2, "dropped": 1])
        #expect(own.title(people: all) == "coord" && own.openCount == 2 && own.plannedCount == 5)
        #expect(try #require(own.startedAt).ISO8601Format().hasPrefix("2026-12-28"))
        let old = ledger("unmapped.01a012b6-849b-79ea-9219-73f91cfa200d", [:])
        #expect(try #require(old.startedAt).ISO8601Format().hasPrefix("2026-08-"))
        #expect(!old.isShared)
        let shared = ledger("projects.rafiki", [:])
        #expect(shared.title(people: all) == "rafiki" && shared.isShared && shared.startedAt == nil)
        let closed = ledger("child.c_x", [:])
        #expect(closed.title(people: all) == "Closed agent" && closed.startedAt == nil)
        #expect(closed.title(people: all, names: ["c_x": "helper"]) == "helper")
    }

    @Test func sharedListsAndRunningAgentsWithWorkComeFirst() {
        let all = people(["c_done": "idle", "c_gone": "exited"])
        let (current, old) = TaskOverview.split(
            [
                ledger("child.c_gone", ["pending": 1]), ledger("child.c_done", ["completed": 1]),
                ledger(ownList, ["pending": 1]), ledger("projects.b", ["pending": 1]),
                ledger("projects.a", ["completed": 1]),
                ledger("unmapped.01a012b6-849b-79ea-9219-73f91cfa200d", ["pending": 1]),
            ], people: all)
        #expect(current.map(\.scope) == ["projects.b", "projects.a", ownList])
        #expect(old.first?.scope.hasPrefix("unmapped.") == true && old.count == 3)
    }

    @Test func aSearchWantsEveryWordAndTheFilterItsStanding() {
        let all = people([:])
        let rows = [
            row("1", "completed", "Store the key"), row("2", "failed", "Read the key"),
            row("3", "pending", "Show the key", waitsFor: ["2"]), row("4", "pending", "Write docs"),
        ]
        let lists = [ownList: TaskList(scope: ownList, rows: rows)]
        func found(_ query: String, _ filter: TaskOverview.Filter = .all) -> [String] {
            TaskOverview.matches(
                in: [ledger(ownList, [:]), ledger("projects.unread", [:])], lists: lists, query: query,
                filter: filter, people: all
            ).flatMap(\.tasks).map(\.handle)
        }
        #expect(found("KEY the") == ["1", "2", "3"])
        #expect(found("key docs") == [])
        #expect(found("4") == ["4"])
        #expect(found("", .ready) == ["4"])
        #expect(found("", .waiting) == ["3"])
        #expect(found("key", .attention) == ["2"])
    }
}

@Suite @MainActor struct TaskStoreTests {
    private func store(_ server: StubServer) throws -> TaskStore {
        try TaskStore(client: RafikiClient(baseURL: server.url, token: nil), pause: .milliseconds(1))
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test func aListIsReadWithAllItsPagesAndTheDroppedTasks() async throws {
        let server = try await StubServer { request in
            let ask = try request.message(Rafiki_V1_ListTasksRequest.self)
            #expect(ask.ledger == ownList && ask.includeDropped)
            return try .unary(
                Rafiki_V1_ListTasksResponse.with {
                    $0.tasks = [row(ask.pageToken.isEmpty ? "1" : "2")]
                    $0.nextPageToken = ask.pageToken.isEmpty ? "next" : ""
                })
        }
        let store = try store(server)
        await store.openList(ownList)
        #expect(store.lists[ownList]?.tasks.map(\.handle) == ["1", "2"])
    }

    @Test func onlyAnOpenListIsReadAgainWhenItsTasksChange() async throws {
        let count = Mutex(0)
        let server = try await StubServer { _ in
            let count = count.withLock { count in
                count += 1
                return count
            }
            return try .unary(
                Rafiki_V1_ListTasksResponse.with { $0.tasks = [row("1", "pending", "read \(count)")] })
        }
        let store = try store(server)
        await store.openList(ownList)
        store.taskChanged("projects.rafiki.tasks.1")
        store.taskChanged("\(ownList).tasks.1")
        store.taskChanged("\(ownList).tasks.2.1")
        try await until { store.lists[ownList]?["1"]?.text == "read 2" }
        store.connectionOpened()
        try await until { store.lists[ownList]?["1"]?.text == "read 3" }
        store.closeList(ownList)
        store.taskChanged("\(ownList).tasks.1")
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.requests.count == 3)
    }

    @Test func aShownListIsFollowedUntilTheViewIsGone() async throws {
        let server = try await StubServer { _ in
            try .unary(Rafiki_V1_ListTasksResponse.with { $0.tasks = [row("1")] })
        }
        let store = try store(server)
        let view = Task { await store.showList(ownList) }
        try await until { store.lists[ownList] != nil }
        store.taskChanged("\(ownList).tasks.1")
        try await until { server.requests.count == 2 }
        view.cancel()
        await view.value
        store.taskChanged("\(ownList).tasks.1")
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.requests.count == 2)
    }

    @Test func aFailedReadKeepsTheListAndSaysWhy() async throws {
        let fails = Mutex(false)
        let server = try await StubServer { _ in
            if fails.withLock({ $0 }) { return try .error(500, code: "internal") }
            return try .unary(Rafiki_V1_ListTasksResponse.with { $0.tasks = [row("1")] })
        }
        let store = try store(server)
        await store.openList(ownList)
        fails.withLock { $0 = true }
        await store.openList(ownList)
        #expect(store.lists[ownList]?.tasks.count == 1 && store.listErrors[ownList] != nil)
    }

    @Test func everythingIsReadByTheRootsOfTheListsAndForgottenWithTheOverview() async throws {
        let server = try await StubServer { request in
            if request.method == "ListLedgers" {
                return try .unary(
                    Rafiki_V1_ListLedgersResponse.with {
                        $0.ledgers = [ownList, "projects.a", "projects.b"].map { scope in
                            .with { $0.scope = scope }
                        }
                    })
            }
            let ask = try request.message(Rafiki_V1_ListTasksRequest.self)
            return try .unary(
                Rafiki_V1_ListTasksResponse.with {
                    $0.tasks =
                        ask.scopeUnder == "child"
                        ? [row("1")]
                        : [row("1", scope: "projects.a"), row("1", scope: "projects.b")]
                })
        }
        let store = try store(server)
        await store.openOverview()
        #expect(store.ledgers.count == 3 && store.lists.isEmpty)
        await store.loadEverything()
        await store.loadEverything()
        #expect(store.hasEverything && Set(store.lists.keys) == [ownList, "projects.a", "projects.b"])
        #expect(server.requests.map(\.method) == ["ListLedgers", "ListTasks", "ListTasks"])
        store.closeOverview()
        #expect(!store.hasEverything && store.lists.isEmpty)
    }

    @Test func theNameOfAClosedAgentIsAskedForOnce() async throws {
        let server = try await StubServer { request in
            let ask = try request.message(Rafiki_V1_GetChildRequest.self)
            #expect(ask.includeClosed)
            return try .unary(Rafiki_V1_GetChildResponse.with { $0.child.name = "helper" })
        }
        let store = try store(server)
        await store.loadName("c_x")
        await store.loadName("c_x")
        #expect(store.names == ["c_x": "helper"] && server.requests.count == 1)
    }
}
