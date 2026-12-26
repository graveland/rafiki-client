import Foundation
import RafikiSDK
import SwiftProtobuf
import Synchronization
import Testing

@testable import RafikiKit

private func accepted() throws -> StubServer.Answer {
    try .unary(Rafiki_V1_SendResponse())
}

@MainActor
@Suite struct ComposerTests {
    private func client(_ server: StubServer) throws -> RafikiClient {
        try RafikiClient(baseURL: server.url, token: "t")
    }

    private func sendRequest(_ request: StubServer.Request) throws -> Rafiki_V1_SendRequest {
        try request.message(Rafiki_V1_SendRequest.self)
    }

    private func sends(_ server: StubServer) throws -> [Rafiki_V1_SendRequest] {
        try server.requests.filter { $0.method == "Send" }.map(sendRequest)
    }

    private func waitUntil(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    @Test func sendIsASteerAndQueueIsAPrompt() async throws {
        let server = try await StubServer { _ in try accepted() }
        let composer = Composer(client: try client(server), childID: "c1")
        composer.text = "look at the build"
        await composer.submit(.send)
        #expect(composer.text.isEmpty)
        #expect(composer.error == nil)
        composer.text = "and the tests"
        await composer.submit(.queue)
        #expect(composer.text.isEmpty)
        let requests = try sends(server)
        #expect(requests.count == 2)
        #expect(requests[0].childID == "c1")
        #expect(requests[0].mode == .steer)
        #expect(requests[0].blocks.count == 1)
        #expect(requests[0].blocks[0].index == 0)
        #expect(requests[0].blocks[0].text.text == "look at the build")
        #expect(requests[1].mode == .prompt)
        #expect(requests[1].blocks.count == 1)
        #expect(requests[1].blocks[0].text.text == "and the tests")
    }

    @Test func aCommandIsAlwaysAPrompt() async throws {
        let server = try await StubServer { _ in try accepted() }
        let composer = Composer(client: try client(server), childID: "c1")
        for command in ["/clear", "/compact keep the schema", "/exit", "/model claude-sonnet-5"] {
            composer.text = command
            await composer.submit(.send)
            #expect(composer.error == nil)
        }
        let requests = try sends(server)
        #expect(requests.count == 4)
        #expect(requests.allSatisfy { $0.mode == .prompt })
        #expect(requests.allSatisfy { $0.blocks.count == 1 })
    }

    @Test func aFailedSendKeepsTheText() async throws {
        let server = try await StubServer { _ in
            try .error(403, code: "permission_denied")
        }
        let composer = Composer(client: try client(server), childID: "c1")
        composer.text = "keep me"
        await composer.submit(.send)
        #expect(composer.text == "keep me")
        #expect(composer.error == "permission_denied")
        #expect(composer.canSend)
    }

    @Test func aLostSendSaysItMayHaveArrived() async throws {
        for answer in [
            StubServer.Answer.proxyError(503),
            try StubServer.Answer.error(504, code: "deadline_exceeded"),
        ] {
            let server = try await StubServer { _ in answer }
            let composer = Composer(client: try client(server), childID: "c1")
            composer.text = "did it land"
            await composer.submit(.send)
            #expect(composer.text == "did it land")
            #expect(
                composer.error
                    == "The message may have been sent. Check the transcript before sending it again.")
        }
    }

    @Test func aCancelledSendSaysItMayHaveArrived() async throws {
        let server = try await StubServer { _ in
            try .error(499, code: "canceled")
        }
        let composer = Composer(client: try client(server), childID: "c1")
        composer.text = "cut off"
        await composer.submit(.send)
        #expect(composer.text == "cut off")
        #expect(
            composer.error
                == "The message may have been sent. Check the transcript before sending it again.")
    }

    @Test func aSendIsMadeOnce() async throws {
        let server = try await StubServer { _ in .proxyError(503) }
        let composer = Composer(client: try client(server), childID: "c1")
        composer.text = "once"
        await composer.submit(.send)
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.requests.filter { $0.method == "Send" }.count == 1)
        #expect(composer.text == "once")
    }

    @Test func textTypedDuringASendSurvives() async throws {
        let typed = Mutex(false)
        let server = try await StubServer { _ in
            while !typed.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.005) }
            return try accepted()
        }
        let composer = Composer(client: try client(server), childID: "c1")
        composer.text = "first"
        let sending = Task { await composer.submit(.send) }
        #expect(await waitUntil { server.requests.contains { $0.method == "Send" } })
        composer.text = "first and second"
        typed.withLock { $0 = true }
        await sending.value
        #expect(composer.text == " and second")
        #expect(composer.error == nil)
    }

    @Test func aReplacedClientSendsTheKeptText() async throws {
        let old = try await StubServer { _ in .proxyError(503) }
        let fresh = try await StubServer { _ in try accepted() }
        let composer = Composer(client: try client(old), childID: "c1")
        composer.text = "kept"
        await composer.submit(.send)
        #expect(composer.text == "kept")
        #expect(composer.error != nil)
        composer.client = try client(fresh)
        await composer.submit(.send)
        #expect(composer.text.isEmpty)
        #expect(composer.error == nil)
        let requests = try sends(fresh)
        #expect(requests.count == 1)
        #expect(requests[0].blocks.first?.text.text == "kept")
        #expect(requests[0].mode == .steer)
    }

    @Test func blankTextIsNotSent() async throws {
        let server = try await StubServer { _ in try accepted() }
        let composer = Composer(client: try client(server), childID: "c1")
        #expect(!composer.canSend)
        await composer.submit(.send)
        composer.text = "  \n\t "
        #expect(!composer.canSend)
        await composer.submit(.queue)
        #expect(server.requests.isEmpty)
        #expect(composer.text == "  \n\t ")
        #expect(composer.error == nil)
    }

    @Test func stopKeepsTheText() async throws {
        let server = try await StubServer { _ in try accepted() }
        let composer = Composer(client: try client(server), childID: "c1")
        composer.text = "draft"
        await composer.stop()
        #expect(composer.text == "draft")
        #expect(composer.error == nil)
        let requests = try sends(server)
        #expect(requests.count == 1)
        #expect(requests[0].mode == .abort)
        #expect(requests[0].childID == "c1")
        #expect(requests[0].blocks.isEmpty)
    }

    @Test func theSlashTable() {
        let cases: [(String, Bool)] = [
            ("/clear", true),
            ("  /clear  ", true),
            ("/compact keep the schema", true),
            ("/exit", true),
            ("/model claude-sonnet-5", true),
            ("/model", true),
            ("/modelx", false),
            ("/clearx", false),
            ("/Clear", false),
            ("/", false),
            ("//clear", false),
            ("clear", false),
            ("hello /clear", false),
            ("/unknown", false),
            ("/compact\nline two", true),
            ("", false),
        ]
        for (text, expected) in cases {
            #expect(SlashCommand.isCommand(text) == expected, "isCommand(\(text.debugDescription))")
        }
    }
}
