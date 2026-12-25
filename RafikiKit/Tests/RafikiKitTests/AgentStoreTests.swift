import Foundation
import RafikiSDK
import Synchronization
import Testing

@testable import RafikiKit

private func listing(_ summaries: [Rafiki_V1_ChildSummary])
    -> Rafiki_V1_ListChildrenResponse
{
    var response = Rafiki_V1_ListChildrenResponse()
    response.children = summaries
    return response
}

private func summary(
    _ id: String, _ name: String = "", status: String = "idle", latest: Int32? = nil
) -> Rafiki_V1_ChildSummary {
    var value = Rafiki_V1_ChildSummary()
    value.childID = id
    value.name = name
    value.status = status
    if let latest { value.latestOrdinal = latest }
    return value
}

private func statusEvent(_ id: String, _ state: String, ordinal: Int32? = nil)
    -> Rafiki_V1_Event
{
    var event = Rafiki_V1_Event()
    event.childID = id
    if let ordinal { event.ordinal = ordinal }
    var payload = Rafiki_V1_AgentStatus()
    payload.state = state
    event.payload = .agentStatus(payload)
    return event
}

private func closedEvent(_ id: String, ordinal: Int32? = nil) -> Rafiki_V1_Event {
    var event = Rafiki_V1_Event()
    event.childID = id
    if let ordinal { event.ordinal = ordinal }
    event.payload = .childClosed(Rafiki_V1_ChildClosed())
    return event
}

private func isMethod(_ request: StubServer.Request, _ name: String) -> Bool {
    request.method.lowercased() == name
}

private func listRequests(_ server: StubServer) -> Int {
    server.requests.filter { isMethod($0, "listchildren") }.count
}

private func streamRequests(_ server: StubServer) -> Int {
    server.requests.filter { isMethod($0, "streamevents") }.count
}

@MainActor
private func waitUntil(
    _ timeout: Duration = .seconds(5), _ condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

@Suite @MainActor struct AgentStoreTests {
    private static let followTypes = [
        "turn_end", "agent_status", "operator_state", "child_renamed", "error", "retry",
        "child_spawned", "child_exited", "child_closed",
    ]

    @Test func theFollowCursorNamesEveryAgentWithAnOrdinal() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                return try StubServer.Answer.unary(
                    listing([
                        summary("c1", "one", latest: 7),
                        summary("c2", "two", latest: nil),
                    ]))
            }
            return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        let before = Date()
        store.start()
        let ready = await waitUntil {
            store.state == .live && streamRequests(server) > 0
        }
        #expect(ready)
        let request = try #require(
            server.requests.last { isMethod($0, "streamevents") })
        let decoded = try request.message(Rafiki_V1_StreamEventsRequest.self)
        #expect(decoded.subject.all == true)
        #expect(decoded.tier == .durable)
        #expect(decoded.types == Self.followTypes)
        #expect(decoded.cursor.ordinals == ["c1": 7])
        #expect(decoded.cursor.hasFloor)
        let floor = decoded.cursor.floor
        let floorDate = Date(
            timeIntervalSince1970: TimeInterval(floor.seconds) + Double(floor.nanos) / 1_000_000_000)
        let expected = before.addingTimeInterval(-600)
        #expect(abs(floorDate.timeIntervalSince(expected)) < 10)
        store.stop()
    }

    @Test func anInterruptionListsAgain() async throws {
        let streams = Mutex(0)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                return try StubServer.Answer.unary(
                    listing([summary("c1", "one", latest: 1)]))
            }
            let number = streams.withLock {
                $0 += 1
                return $0
            }
            return try StubServer.Answer.stream([Rafiki_V1_Event](), number == 1 ? .end : .silent)
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        let listedAgain = await waitUntil {
            store.state == .live && listRequests(server) >= 2
        }
        #expect(listedAgain)
        #expect(listRequests(server) == 2)
        store.stop()
    }

    @Test func aClosedChildListsAgain() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                return try StubServer.Answer.unary(
                    listing([summary("c1", "one", latest: 1)]))
            }
            return try StubServer.Answer.stream([closedEvent("c1", ordinal: 2)], .silent)
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        #expect(await waitUntil { listRequests(server) >= 2 })
        try? await Task.sleep(for: .milliseconds(150))
        #expect(listRequests(server) == 2)
        store.stop()
    }

    @Test func aBurstMakesOneCall() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                return try StubServer.Answer.unary(
                    listing([
                        summary("c1", "one", latest: 1),
                        summary("c2", "two", latest: 1),
                    ]))
            }
            return try StubServer.Answer.stream(
                [closedEvent("c1", ordinal: 2), closedEvent("c2", ordinal: 2)], .silent)
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        #expect(await waitUntil { listRequests(server) >= 2 })
        try? await Task.sleep(for: .milliseconds(150))
        #expect(listRequests(server) == 2)
        store.stop()
    }

    @Test func anUnlistedAgentAsksOnce() async throws {
        let streams = Mutex(0)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                return try StubServer.Answer.unary(listing([]))
            }
            let number = streams.withLock {
                $0 += 1
                return $0
            }
            if number == 1 {
                return try StubServer.Answer.stream(
                    [statusEvent("c_ghost", "idle", ordinal: 1)], .end)
            }
            return try StubServer.Answer.stream(
                [statusEvent("c_ghost", "idle", ordinal: 2)], .silent)
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        let asked = await waitUntil {
            store.state == .live && streamRequests(server) >= 2
        }
        #expect(asked)
        try? await Task.sleep(for: .milliseconds(400))
        #expect(listRequests(server) == 2)
        #expect(store.tree.agent("c_ghost") == nil)
        store.stop()
    }

    @Test func unauthenticatedEndsInFailed() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                return try StubServer.Answer.error(401, code: "unauthenticated")
            }
            return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        #expect(
            await waitUntil {
                if case .failed = store.state { return true }
                return false
            })
        guard case .failed(let error) = store.state else {
            Issue.record("state was not failed")
            return
        }
        #expect(error.kind == .unauthenticated)
        #expect(store.tree.rows(collapsed: []).isEmpty)
        store.stop()
    }

    @Test func aReconcileThatIsUnauthenticatedEndsInFailed() async throws {
        let lists = Mutex(0)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                let number = lists.withLock {
                    $0 += 1
                    return $0
                }
                if number == 1 {
                    return try StubServer.Answer.unary(
                        listing([summary("c1", "one", latest: 1)]))
                }
                return try StubServer.Answer.error(401, code: "unauthenticated")
            }
            return try StubServer.Answer.stream([closedEvent("c1", ordinal: 2)], .silent)
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        #expect(await waitUntil { store.state == .live })
        #expect(
            await waitUntil {
                if case .failed = store.state { return true }
                return false
            })
        guard case .failed(let error) = store.state else {
            Issue.record("state was not failed")
            return
        }
        #expect(error.kind == .unauthenticated)
        #expect(store.tree.agent("c1") != nil)
        #expect(store.snapshot?.children.map(\.childID) == ["c1"])
        store.stop()
    }

    @Test func aDeadlineIsRetried() async throws {
        let lists = Mutex(0)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                let number = lists.withLock {
                    $0 += 1
                    return $0
                }
                if number == 1 {
                    return try StubServer.Answer.error(504, code: "deadline_exceeded")
                }
                return try StubServer.Answer.unary(
                    listing([summary("c1", "one", latest: 1)]))
            }
            return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        let retried = await waitUntil {
            store.state == .live && listRequests(server) >= 2
        }
        #expect(retried)
        #expect(listRequests(server) == 2)
        #expect(store.tree.agent("c1") != nil)
        store.stop()
    }

    @Test func stopIgnoresALateAnswer() async throws {
        let lists = Mutex(0)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                let number = lists.withLock {
                    $0 += 1
                    return $0
                }
                if number > 1 {
                    Thread.sleep(forTimeInterval: 0.3)
                    return try StubServer.Answer.unary(
                        listing([
                            summary("c1", "one", latest: 1),
                            summary("c2", "two", latest: 1),
                        ]))
                }
                return try StubServer.Answer.unary(
                    listing([summary("c1", "one", latest: 1)]))
            }
            return try StubServer.Answer.stream([closedEvent("c1", ordinal: 2)], .silent)
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        #expect(await waitUntil { store.state == .live })
        #expect(await waitUntil { listRequests(server) >= 2 })
        store.stop()
        try? await Task.sleep(for: .milliseconds(600))
        #expect(store.state == .stopped)
        #expect(store.snapshot?.children.map(\.childID) == ["c1"])
        #expect(store.tree.agent("c1") != nil)
        #expect(store.tree.agent("c2") == nil)
    }

    @Test func releasingTheStoreCancelsItsStream() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                return try StubServer.Answer.unary(listing([]))
            }
            return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        var store: AgentStore? = AgentStore(client: client)
        store?.start()
        #expect(
            await waitUntil {
                store?.state == .live && streamRequests(server) > 0
            })
        store = nil
        #expect(await waitUntil { server.abandoned > 0 })
    }
    @Test func refreshWhileTheFirstListKeepsFailingReturns() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                return .proxyError(503)
            }
            return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        #expect(
            await waitUntil {
                if case .reconnecting = store.state { return true }
                return false
            })
        let first = Mutex(false)
        let second = Mutex(false)
        let started = ContinuousClock.now
        let firstTask = Task { @MainActor in
            await store.refresh()
            first.withLock { $0 = true }
        }
        let secondTask = Task { @MainActor in
            await store.refresh()
            second.withLock { $0 = true }
        }
        let bothReturned = await waitUntil(.seconds(1)) {
            first.withLock { $0 } && second.withLock { $0 }
        }
        #expect(bothReturned)
        #expect(ContinuousClock.now - started < .milliseconds(400))
        store.stop()
        firstTask.cancel()
        secondTask.cancel()
    }

    @Test func refreshWhileStartIsAlsoCalledReturns() async throws {
        let lists = Mutex(0)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                let number = lists.withLock {
                    $0 += 1
                    return $0
                }
                if number == 1 {
                    Thread.sleep(forTimeInterval: 0.15)
                }
                return try StubServer.Answer.unary(
                    listing([summary("c1", "one", latest: 1)]))
            }
            return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        #expect(await waitUntil { listRequests(server) >= 1 })
        let finished = Mutex(false)
        let refreshTask = Task { @MainActor in
            await store.refresh()
            finished.withLock { $0 = true }
        }
        try? await Task.sleep(for: .milliseconds(50))
        store.start()
        #expect(await waitUntil(.seconds(2)) { finished.withLock { $0 } })
        #expect(await waitUntil { store.state == .live })
        store.stop()
        refreshTask.cancel()
    }

    @Test func refreshDuringABackoffReturns() async throws {
        let streams = Mutex(0)
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                return try StubServer.Answer.unary(
                    listing([summary("c1", "one", latest: 1)]))
            }
            let number = streams.withLock {
                $0 += 1
                return $0
            }
            return try StubServer.Answer.stream([Rafiki_V1_Event](), number == 1 ? .end : .silent)
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        #expect(await waitUntil { streamRequests(server) >= 1 })
        #expect(
            await waitUntil {
                if case .reconnecting = store.state { return true }
                return false
            })
        let finished = Mutex(false)
        let started = ContinuousClock.now
        let refreshTask = Task { @MainActor in
            await store.refresh()
            finished.withLock { $0 = true }
        }
        #expect(await waitUntil(.seconds(1)) { finished.withLock { $0 } })
        #expect(ContinuousClock.now - started < .milliseconds(400))
        #expect(await waitUntil { store.state == .live })
        store.stop()
        refreshTask.cancel()
    }
}
