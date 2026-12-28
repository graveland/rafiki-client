import Foundation
import Testing
import UserNotifications

@testable import RafikiPush

/// Sealed by `Seal` of rafiki's `pkg/push`, with a server key made from 32 bytes of 1 and a message
/// key of 32 bytes of 2.
private let sealed = Data(
    base64Encoded: """
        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
        """, options: .ignoreUnknownCharacters)!

private let server = UUID()

private func permit(
    _ name: String = "permit-1", serverKey: String = "iojj3XQJ8ZX9UtstPLpdcspnCb8dlBIb83SIAbQPb1w=",
    messageKey: UInt8 = 2
) -> PushPermit {
    PushPermit(
        permit: name, serverKey: Data(base64Encoded: serverKey)!,
        messageKey: Data(repeating: messageKey, count: 32),
        server: server, serverName: "Home")
}

@Suite struct PushMessageTests {
    @Test func opensWhatTheDaemonSealed() throws {
        let message = try PushMessage.open(sealed, for: permit())
        #expect(message.kind == .question && message.title == "Merge it?" && message.agent == "builder")
        #expect(message.id == "q_1" && message.also == ["q_2"] && message.closed == ["q_0"])
        #expect(message.agentID == "c_1" && message.time == 1_798_400_000)
    }

    @Test func refusesEverythingElse() {
        #expect(throws: (any Error).self) { try PushMessage.open(sealed, for: permit("permit-2")) }
        #expect(throws: (any Error).self) { try PushMessage.open(sealed, for: permit(messageKey: 3)) }
        #expect(throws: PushMessage.Problem.notFromServer) {
            try PushMessage.open(
                sealed, for: permit(serverKey: "O2onvM62pC1io6jQKm8Nc2UyFXcd4kOmOsBIoYtZ2ik="))
        }
        for size in [0, 10, 32, 60] {
            #expect(throws: (any Error).self) { try PushMessage.open(sealed.prefix(size), for: permit()) }
        }
    }

    @Test func fillsANotificationThatATapCanOpen() throws {
        let info: [AnyHashable: Any] = ["permit": "permit-1", "sealed": sealed.base64EncodedString()]
        #expect(PushNotifications.open(info, permits: []) == nil)
        let opened = try #require(PushNotifications.open(info, permits: [permit("other"), permit()]))
        let content = UNMutableNotificationContent()
        PushNotifications.fill(content, with: opened.message, permit: opened.permit, namesServer: true)
        #expect(content.title == "builder · Home" && content.subtitle == "Merge it?")
        #expect(content.body == "It is ready – 🦦\nAnd one more question.")
        #expect(PushNotifications.target(content.userInfo) == .init(server: server, place: .question("q_1")))
        #expect(PushNotifications.records(content.userInfo) == ["q_1", "q_2"])
        #expect(PushNotifications.target(["permit": "x"]) == nil)
        #expect(PushNotifications.mark(of: info) == sealed.base64EncodedString())
        #expect(PushNotifications.mark(of: ["code": "123"]) == "123")
        #expect(PushNotifications.mark(of: ["permit": "x"]) == nil)
    }

    @Test func aProposalOpensItsMemory() throws {
        func filled(_ json: String) throws -> UNMutableNotificationContent {
            let message = try JSONDecoder().decode(PushMessage.self, from: Data(json.utf8))
            let content = UNMutableNotificationContent()
            PushNotifications.fill(content, with: message, permit: permit(), namesServer: false)
            return content
        }
        let change = try filled(
            #"{"kind":"memory","id":"m1","also":["m2"],"agent":"a","title":"user.x","body":"Be **terse**."}"#)
        #expect(change.subtitle == "Wants to change an instruction")
        #expect(change.body == "user.x\nBe terse.\nAnd one more proposal.")
        #expect(PushNotifications.target(change.userInfo) == .init(server: server, place: .proposal("m1")))
        #expect(PushNotifications.records(change.userInfo) == ["m1", "m2"])
        let deletion = try filled(#"{"kind":"memory","id":"m1","title":"user.x"}"#)
        #expect(deletion.subtitle == "Wants to delete an instruction" && deletion.body == "user.x")
    }

    @Test func aNoticeOpensItsAgentAndIsNoQuestionThatCloses() throws {
        let message = try JSONDecoder().decode(
            PushMessage.self,
            from: Data(
                #"{"kind":"notice","id":"n_1","agent":"builder","agent_id":"c_1","title":"Out"}"#.utf8))
        let content = UNMutableNotificationContent()
        PushNotifications.fill(content, with: message, permit: permit(), namesServer: false)
        #expect(content.title == "builder" && content.subtitle == "Out" && content.body.isEmpty)
        #expect(PushNotifications.target(content.userInfo) == .init(server: server, place: .agent("c_1")))
        #expect(PushNotifications.records(content.userInfo).isEmpty)
    }

    @Test func showsMarkdownWithoutItsMarks() {
        #expect(
            PushText.plain("# Title\n\nUse `a_b` or [this](https://x.example)\n- one\n```sh\nls *.go\n```")
                == "Title\nUse a_b or this\n• one\nls *.go")
    }
}
