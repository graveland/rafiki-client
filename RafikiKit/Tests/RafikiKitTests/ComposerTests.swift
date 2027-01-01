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
            #expect(composer.outgoing.isEmpty)
        }
        let requests = try sends(server)
        #expect(requests.count == 4)
        #expect(requests.allSatisfy { $0.mode == .prompt })
        #expect(requests.allSatisfy { $0.blocks.count == 1 })
    }

    private func failure(_ composer: Composer) -> String? {
        guard case .failed(let message)? = composer.outgoing.first?.state else { return nil }
        return message
    }

    private func row(_ id: String, _ text: String, isUser: Bool = true, hasImages: Bool = false)
        -> DeliveredRow
    {
        DeliveredRow(id: id, isUser: isUser, text: text, hasImages: hasImages)
    }

    @Test func aFailedMessageWaitsForTheOperator() async throws {
        let server = try await StubServer { _ in
            try .error(403, code: "permission_denied")
        }
        let composer = Composer(client: try client(server), childID: "c1")
        composer.text = "keep me"
        await composer.submit(.send)
        #expect(composer.text.isEmpty)
        #expect(composer.outgoing.map(\.text) == ["keep me"])
        #expect(failure(composer) == "permission_denied")
        composer.forgetSent(olderThan: 0)
        composer.rowsChanged([row("m1", "do keep me posted")])
        #expect(composer.outgoing.count == 1)
        composer.text = "typed since"
        composer.edit(composer.outgoing[0].id)
        #expect(composer.text == "keep me\ntyped since")
        #expect(composer.outgoing.isEmpty)
        await composer.submit(.send)
        composer.discard(composer.outgoing[0].id)
        #expect(composer.outgoing.isEmpty)
        #expect(composer.text.isEmpty)
    }

    @Test func aFocusRequestIsAnsweredOnce() async throws {
        let server = try await StubServer { _ in try accepted() }
        let composer = Composer(client: try client(server), childID: "c1")
        #expect(composer.takeFocusRequest() == false)
        composer.requestFocus()
        #expect(composer.takeFocusRequest() == true)
        #expect(composer.takeFocusRequest() == false)
        composer.requestFocus()
        composer.requestFocus()
        #expect(composer.takeFocusRequest() == true)
        #expect(composer.takeFocusRequest() == false)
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
            #expect(
                failure(composer)
                    == "This may have been sent. Check the conversation before you retry.")
            composer.rowsChanged([row("m1", "did it land")])
            #expect(composer.outgoing.isEmpty)
        }
    }

    @Test func aCancelledSendSaysItMayHaveArrived() async throws {
        let server = try await StubServer { _ in
            try .error(499, code: "canceled")
        }
        let composer = Composer(client: try client(server), childID: "c1")
        composer.text = "cut off"
        await composer.submit(.send)
        #expect(
            failure(composer)
                == "This may have been sent. Check the conversation before you retry.")
    }

    @Test func aSendIsMadeOnce() async throws {
        let server = try await StubServer { _ in .proxyError(503) }
        let composer = Composer(client: try client(server), childID: "c1")
        composer.text = "once"
        await composer.submit(.send)
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.requests.filter { $0.method == "Send" }.count == 1)
        #expect(composer.outgoing.map(\.text) == ["once"])
    }

    @Test func messagesGoOutInOrderWhileTheNextIsTyped() async throws {
        let open = Mutex(false)
        let server = try await StubServer { _ in
            while !open.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.005) }
            return try accepted()
        }
        let composer = Composer(client: try client(server), childID: "c1")
        composer.text = "first"
        let first = Task { await composer.submit(.send) }
        #expect(await waitUntil { server.requests.contains { $0.method == "Send" } })
        #expect(composer.text.isEmpty)
        #expect(composer.outgoing.map(\.state) == [.sending])
        composer.text = "second"
        #expect(composer.canSend)
        let second = Task { await composer.submit(.send) }
        #expect(await waitUntil { composer.outgoing.count == 2 })
        composer.text = "third"
        try await Task.sleep(for: .milliseconds(50))
        #expect(try sends(server).count == 1)
        open.withLock { $0 = true }
        await first.value
        await second.value
        #expect(composer.text == "third")
        #expect(try sends(server).map { $0.blocks[0].text.text } == ["first", "second"])
        composer.rowsChanged([row("m1", "first")])
        #expect(composer.outgoing.map(\.text) == ["second"])
        composer.forgetSent(olderThan: 3600)
        #expect(composer.outgoing.count == 1)
        composer.forgetSent(olderThan: 0)
        #expect(composer.outgoing.isEmpty)
    }

    @Test func aRowAccountsForOneMessage() async throws {
        let server = try await StubServer { _ in try accepted() }
        let composer = Composer(client: try client(server), childID: "c1")
        let old = row("m1", "yes")
        for _ in 0..<2 {
            composer.text = "yes "
            await composer.submit(.send, lastRow: "m1")
        }
        composer.rowsChanged([old])
        #expect(composer.outgoing.count == 2)
        composer.rowsChanged([old, row("m2", "yes", isUser: false), row("m3", "yes")])
        #expect(composer.outgoing.count == 1)
        composer.rowsChanged([old, row("m3", "yes")])
        #expect(composer.outgoing.count == 1)
        composer.rowsChanged([old, row("m3", "yes"), row("m4", "yes")])
        #expect(composer.outgoing.isEmpty)
    }

    @Test func messagesReadTogetherShareARow() async throws {
        let server = try await StubServer { _ in try accepted() }
        let composer = Composer(client: try client(server), childID: "c1")
        for text in ["one thing", "another"] {
            composer.text = text
            await composer.submit(.send)
        }
        composer.rowsChanged([row("m1", "one thing\nanother")])
        #expect(composer.outgoing.isEmpty)
    }

    @Test func aRetryUsesTheReplacedClient() async throws {
        let old = try await StubServer { _ in .proxyError(503) }
        let fresh = try await StubServer { _ in try accepted() }
        let composer = Composer(client: try client(old), childID: "c1")
        composer.text = "kept"
        await composer.submit(.queue)
        #expect(failure(composer) != nil)
        composer.client = try client(fresh)
        await composer.retry(composer.outgoing[0].id)
        #expect(composer.outgoing.count == 1)
        #expect(failure(composer) == nil)
        let requests = try sends(fresh)
        #expect(requests.count == 1)
        #expect(requests[0].blocks.first?.text.text == "kept")
        #expect(requests[0].mode == .prompt)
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
