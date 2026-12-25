import Foundation
import RafikiSDK
import SwiftProtobuf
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
    _ id: String, status: String = "idle", parent: String = ""
) -> Rafiki_V1_ChildSummary {
    var value = Rafiki_V1_ChildSummary()
    value.childID = id
    value.name = id
    value.parentChildID = parent
    value.status = status
    return value
}

private func isMethod(_ request: StubServer.Request, _ name: String) -> Bool {
    request.method.lowercased() == name
}

private func listRequests(_ server: StubServer) -> Int {
    server.requests.filter { isMethod($0, "listchildren") }.count
}

private func methods(_ server: StubServer, from index: Int) -> [String] {
    server.requests[index...].map { $0.method.lowercased() }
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

private func liveServer() async throws -> StubServer {
    try await StubServer { request in
        if isMethod(request, "listchildren") {
            return try StubServer.Answer.unary(listing([summary("c1")]))
        }
        if isMethod(request, "streamevents") {
            return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
        }
        if isMethod(request, "kill") {
            return try StubServer.Answer.unary(Rafiki_V1_KillResponse())
        }
        if isMethod(request, "close") {
            return try StubServer.Answer.unary(Rafiki_V1_CloseResponse())
        }
        return try StubServer.Answer.error(404, code: "not_found")
    }
}

@Suite @MainActor struct AgentActionsTests {
    @Test func closingALiveAgentKillsFirst() async throws {
        let server = try await liveServer()
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        #expect(await waitUntil { store.state == .live })
        #expect(
            await waitUntil {
                server.requests.contains { isMethod($0, "streamevents") }
            })
        let actions = AgentActions(client: client, agents: store)
        let before = server.requests.count

        let warning = try await actions.close("c1", includingDescendants: true)
        #expect(warning == nil)
        #expect(await waitUntil { listRequests(server) >= 2 })
        #expect(methods(server, from: before) == ["kill", "close", "listchildren"])
        let kill = try #require(server.requests.first { isMethod($0, "kill") })
            .message(Rafiki_V1_KillRequest.self)
        #expect(kill.childID == "c1")
        #expect(kill.scope == .targetAndDescendants)
        let close = try #require(server.requests.first { isMethod($0, "close") })
            .message(Rafiki_V1_CloseRequest.self)
        #expect(close.childID == "c1")
        #expect(close.scope == .targetAndDescendants)
        store.stop()
    }

    @Test func aKillThatFindsItExitedStillCloses() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "kill") {
                return try StubServer.Answer.error(
                    409, code: "failed_precondition", reason: "child_exited")
            }
            if isMethod(request, "close") {
                return try StubServer.Answer.unary(Rafiki_V1_CloseResponse())
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client, held: listing([summary("c1")]))
        let actions = AgentActions(client: client, agents: store)

        let warning = try await actions.close("c1", includingDescendants: false)
        #expect(warning == nil)
        #expect(methods(server, from: 0) == ["kill", "close"])
        let kill = try server.requests[0].message(Rafiki_V1_KillRequest.self)
        #expect(kill.scope == .targetOnly)
        let close = try server.requests[1].message(Rafiki_V1_CloseRequest.self)
        #expect(close.scope == .targetOnly)
    }

    @Test func anUnconfirmedStopWarns() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "kill") {
                return try StubServer.Answer.error(
                    409, code: "failed_precondition", reason: "exited_stop_unconfirmed")
            }
            if isMethod(request, "close") {
                return try StubServer.Answer.unary(Rafiki_V1_CloseResponse())
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client, held: listing([summary("c1")]))
        let actions = AgentActions(client: client, agents: store)

        let warning = try await actions.close("c1", includingDescendants: false)
        #expect(warning == "the stop could not be confirmed")
        #expect(methods(server, from: 0) == ["kill", "close"])
    }

    @Test func aRefusedKillDoesNotClose() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                return try StubServer.Answer.unary(listing([summary("c1")]))
            }
            if isMethod(request, "streamevents") {
                return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
            }
            if isMethod(request, "kill") {
                return try StubServer.Answer.error(
                    400, code: "invalid_argument", reason: "native_subagent")
            }
            if isMethod(request, "close") {
                return try StubServer.Answer.unary(Rafiki_V1_CloseResponse())
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        #expect(await waitUntil { store.state == .live })
        #expect(
            await waitUntil {
                server.requests.contains { isMethod($0, "streamevents") }
            })
        let actions = AgentActions(client: client, agents: store)
        let before = server.requests.count

        var thrown: Error?
        do {
            _ = try await actions.close("c1", includingDescendants: true)
        } catch {
            thrown = error
        }
        #expect((thrown as? RafikiError)?.kind == .other(.invalidArgument))
        #expect((thrown as? RafikiError)?.reason == "native_subagent")
        #expect(await waitUntil { listRequests(server) >= 2 })
        #expect(methods(server, from: before) == ["kill", "listchildren"])
        store.stop()
    }

    @Test func closingAnExitedAgentSkipsTheKill() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "close") {
                return try StubServer.Answer.unary(Rafiki_V1_CloseResponse())
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(
            client: client, held: listing([summary("c1", status: "exited")]))
        let actions = AgentActions(client: client, agents: store)

        let warning = try await actions.close("c1", includingDescendants: true)
        #expect(warning == nil)
        #expect(methods(server, from: 0) == ["close"])
    }

    @Test func closingAnExitedAgentWithALiveSubagentKillsThenCloses() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "kill") {
                return try StubServer.Answer.unary(Rafiki_V1_KillResponse())
            }
            if isMethod(request, "close") {
                return try StubServer.Answer.unary(Rafiki_V1_CloseResponse())
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(
            client: client,
            held: listing([
                summary("c1", status: "exited"),
                summary("c2", status: "running", parent: "c1"),
            ]))
        let actions = AgentActions(client: client, agents: store)

        let warning = try await actions.close("c1", includingDescendants: true)
        #expect(warning == nil)
        #expect(methods(server, from: 0) == ["kill", "close"])
        let kill = try server.requests[0].message(Rafiki_V1_KillRequest.self)
        #expect(kill.childID == "c1")
        #expect(kill.scope == .targetAndDescendants)
        let close = try server.requests[1].message(Rafiki_V1_CloseRequest.self)
        #expect(close.childID == "c1")
        #expect(close.scope == .targetAndDescendants)
    }

    @Test func closingAnExitedAgentWithOnlyExitedSubagentsSkipsTheKill() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "close") {
                return try StubServer.Answer.unary(Rafiki_V1_CloseResponse())
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(
            client: client,
            held: listing([
                summary("c1", status: "exited"),
                summary("c2", status: "exited", parent: "c1"),
            ]))
        let actions = AgentActions(client: client, agents: store)

        let warning = try await actions.close("c1", includingDescendants: true)
        #expect(warning == nil)
        #expect(methods(server, from: 0) == ["close"])
    }

    @Test func closingAnExitedTargetOnlySkipsTheKillWithALiveSubagent() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "close") {
                return try StubServer.Answer.unary(Rafiki_V1_CloseResponse())
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(
            client: client,
            held: listing([
                summary("c1", status: "exited"),
                summary("c2", status: "running", parent: "c1"),
            ]))
        let actions = AgentActions(client: client, agents: store)

        let warning = try await actions.close("c1", includingDescendants: false)
        #expect(warning == nil)
        #expect(methods(server, from: 0) == ["close"])
        let close = try server.requests[0].message(Rafiki_V1_CloseRequest.self)
        #expect(close.scope == .targetOnly)
    }

    @Test func anUnconfirmedSubagentStopWarns() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "kill") {
                return try StubServer.Answer.unary(
                    Rafiki_V1_KillResponse.with { $0.stopUnconfirmedIds = ["c2"] })
            }
            if isMethod(request, "close") {
                return try StubServer.Answer.unary(Rafiki_V1_CloseResponse())
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client, held: listing([summary("c1")]))
        let actions = AgentActions(client: client, agents: store)

        let warning = try await actions.close("c1", includingDescendants: true)
        #expect(warning == "the stop of 1 agent could not be confirmed")
        #expect(methods(server, from: 0) == ["kill", "close"])
    }

    @Test func killScopesFollowTheFlag() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "kill") {
                return try StubServer.Answer.unary(Rafiki_V1_KillResponse())
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client, held: listing([summary("c1")]))
        let actions = AgentActions(client: client, agents: store)

        try await actions.kill("c1", includingDescendants: false)
        try await actions.kill("c1", includingDescendants: true)
        #expect(methods(server, from: 0) == ["kill", "kill"])
        let first = try server.requests[0].message(Rafiki_V1_KillRequest.self)
        let second = try server.requests[1].message(Rafiki_V1_KillRequest.self)
        #expect(first.scope == .targetOnly)
        #expect(second.scope == .targetAndDescendants)
    }

    @Test func renameAndResumeSendTheirFields() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "rename") {
                return try StubServer.Answer.unary(Rafiki_V1_RenameResponse())
            }
            if isMethod(request, "resume") {
                return try StubServer.Answer.unary(Rafiki_V1_ResumeResponse())
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client, held: listing([summary("c1")]))
        let actions = AgentActions(client: client, agents: store)

        try await actions.rename("c1", to: "Fresh name")
        try await actions.resume("c1")
        #expect(methods(server, from: 0) == ["rename", "resume"])
        let rename = try server.requests[0].message(Rafiki_V1_RenameRequest.self)
        #expect(rename.childID == "c1")
        #expect(rename.name == "Fresh name")
        let resume = try server.requests[1].message(Rafiki_V1_ResumeRequest.self)
        #expect(resume.childID == "c1")
    }

    @Test func aRefusedRenameStillRefreshes() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                return try StubServer.Answer.unary(listing([summary("c1")]))
            }
            if isMethod(request, "streamevents") {
                return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
            }
            if isMethod(request, "rename") {
                return try StubServer.Answer.error(
                    409, code: "failed_precondition", reason: "name_taken")
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        #expect(await waitUntil { store.state == .live })
        #expect(
            await waitUntil {
                server.requests.contains { isMethod($0, "streamevents") }
            })
        let actions = AgentActions(client: client, agents: store)
        let before = server.requests.count

        var thrown: Error?
        do {
            try await actions.rename("c1", to: "Taken")
        } catch {
            thrown = error
        }
        #expect((thrown as? RafikiError)?.reason == "name_taken")
        #expect(await waitUntil { listRequests(server) >= 2 })
        #expect(methods(server, from: before) == ["rename", "listchildren"])
        store.stop()
    }

    @Test func aRefusedResumeStillRefreshes() async throws {
        let server = try await StubServer { request in
            if isMethod(request, "listchildren") {
                return try StubServer.Answer.unary(listing([summary("c1")]))
            }
            if isMethod(request, "streamevents") {
                return try StubServer.Answer.stream([Rafiki_V1_Event](), .silent)
            }
            if isMethod(request, "resume") {
                return try StubServer.Answer.error(
                    409, code: "failed_precondition", reason: "child_not_exited")
            }
            return try StubServer.Answer.error(404, code: "not_found")
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let store = AgentStore(client: client)
        store.start()
        #expect(await waitUntil { store.state == .live })
        #expect(
            await waitUntil {
                server.requests.contains { isMethod($0, "streamevents") }
            })
        let actions = AgentActions(client: client, agents: store)
        let before = server.requests.count

        var thrown: Error?
        do {
            try await actions.resume("c1")
        } catch {
            thrown = error
        }
        #expect((thrown as? RafikiError)?.reason == "child_not_exited")
        #expect(await waitUntil { listRequests(server) >= 2 })
        #expect(methods(server, from: before) == ["resume", "listchildren"])
        store.stop()
    }
}
