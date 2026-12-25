import Foundation
import RafikiSDK
import SwiftProtobuf
import Testing

@testable import RafikiKit

private struct TestDefaults {
    let suite: String
    let defaults: UserDefaults

    init() {
        suite = "QuickPromptTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            fatalError("cannot open a defaults suite")
        }
        self.defaults = defaults
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
    }
}

private func summary(
    _ id: String,
    name: String = "",
    parent: String = "",
    kind: String = "",
    status: String = "running",
    displayState: String = "idle"
) -> Rafiki_V1_ChildSummary {
    var value = Rafiki_V1_ChildSummary()
    value.childID = id
    value.name = name
    value.parentChildID = parent
    value.kind = kind
    value.status = status
    value.displayState = displayState
    return value
}

private func tree(_ summaries: [Rafiki_V1_ChildSummary]) -> AgentTree {
    var tree = AgentTree()
    tree.seed(summaries)
    return tree
}

@MainActor
@Suite struct QuickPromptTests {
    private func client(_ server: StubServer) throws -> RafikiClient {
        try RafikiClient(baseURL: server.url, token: "t")
    }

    private func sends(_ server: StubServer) throws -> [Rafiki_V1_SendRequest] {
        try server.requests.filter { $0.method == "Send" }.map {
            try $0.message(Rafiki_V1_SendRequest.self)
        }
    }

    @Test func theDefaultTargetIsTheLastViewed() {
        let defaults = TestDefaults()
        defer { defaults.remove() }

        let fresh = QuickPrompt(defaults: defaults.defaults)
        #expect(fresh.targetID == nil)

        QuickPrompt.rememberViewed("c2", defaults: defaults.defaults)
        let prompt = QuickPrompt(defaults: defaults.defaults)
        #expect(prompt.targetID == "c2")

        QuickPrompt.rememberViewed(nil, defaults: defaults.defaults)
        prompt.useLastViewedTarget()
        #expect(prompt.targetID == nil)
    }

    @Test func showingResetsTheTargetOnlyWhenTheTextIsBlank() {
        let defaults = TestDefaults()
        defer { defaults.remove() }

        QuickPrompt.rememberViewed("last", defaults: defaults.defaults)
        let prompt = QuickPrompt(defaults: defaults.defaults)
        prompt.targetID = "chosen"
        prompt.text = "hello"
        prompt.useLastViewedTargetIfBlank()
        #expect(prompt.targetID == "chosen")

        prompt.text = " \n "
        prompt.useLastViewedTargetIfBlank()
        #expect(prompt.targetID == "last")

        prompt.targetID = "chosen"
        prompt.text = ""
        prompt.useLastViewedTargetIfBlank()
        #expect(prompt.targetID == "last")
    }

    @Test func clearingDropsTheTextErrorAndTarget() async throws {
        let defaults = TestDefaults()
        defer { defaults.remove() }

        let prompt = QuickPrompt(defaults: defaults.defaults)
        prompt.targetID = "c1"
        prompt.text = "kept"
        #expect(!(await prompt.submit()))
        #expect(prompt.error != nil)

        prompt.clear()
        #expect(prompt.text.isEmpty)
        #expect(prompt.error == nil)
        #expect(prompt.targetID == nil)
    }

    @Test func aSpawnFormKeepsItsOwnPromptUnlessItIsBlankAndUnspawned() {
        #expect(!QuickPrompt.canSetSpawnPrompt(formPrompt: "mine", spawned: false))
        #expect(QuickPrompt.canSetSpawnPrompt(formPrompt: " \n ", spawned: false))
        #expect(!QuickPrompt.canSetSpawnPrompt(formPrompt: "mine", spawned: true))
        #expect(!QuickPrompt.canSetSpawnPrompt(formPrompt: "", spawned: true))
        #expect(QuickPrompt.canSetSpawnPrompt(formPrompt: "", spawned: false))
    }

    @Test func anExitedTargetIsDropped() {
        let defaults = TestDefaults()
        defer { defaults.remove() }

        QuickPrompt.rememberViewed("gone", defaults: defaults.defaults)
        let prompt = QuickPrompt(defaults: defaults.defaults)
        let current = tree([
            summary("alive", name: "alive", status: "running", displayState: "idle"),
            summary("scripted", name: "scripted", kind: "script"),
            summary("gone", name: "gone", status: "exited", displayState: "exited"),
            summary("child", name: "child", parent: "alive"),
        ])

        #expect(prompt.candidates(in: current).map(\.id) == ["alive"])

        prompt.dropUnavailableTarget(in: current)
        #expect(prompt.targetID == nil)

        prompt.targetID = "alive"
        prompt.dropUnavailableTarget(in: current)
        #expect(prompt.targetID == "alive")
    }

    @Test func aFailedSendKeepsTheText() async throws {
        let defaults = TestDefaults()
        defer { defaults.remove() }

        let server = try await StubServer { _ in
            try .error(403, code: "permission_denied")
        }
        let prompt = QuickPrompt(defaults: defaults.defaults)
        prompt.targetID = "c1"
        prompt.client = try client(server)
        prompt.text = "keep me"

        let sent = await prompt.submit()
        #expect(!sent)
        #expect(prompt.text == "keep me")
        #expect(prompt.error == "permission_denied")
        #expect(!prompt.isSending)
    }

    @Test func aSendInFlightAcrossAClearLeavesNoError() async throws {
        let defaults = TestDefaults()
        defer { defaults.remove() }

        let server = try await StubServer { _ in
            Thread.sleep(forTimeInterval: 0.15)
            return try .error(403, code: "permission_denied")
        }
        let prompt = QuickPrompt(defaults: defaults.defaults)
        prompt.targetID = "c1"
        prompt.client = try client(server)
        prompt.text = "sent"

        let sending = Task { await prompt.submit() }
        try? await Task.sleep(for: .milliseconds(30))
        prompt.clear()
        let sent = await sending.value
        #expect(!sent)
        #expect(prompt.error == nil)
        #expect(prompt.text.isEmpty)
    }

    @Test func aSendIsMadeOnce() async throws {
        let defaults = TestDefaults()
        defer { defaults.remove() }

        let server = try await StubServer { _ in .proxyError(503) }
        let prompt = QuickPrompt(defaults: defaults.defaults)
        prompt.targetID = "c1"
        prompt.client = try client(server)
        prompt.text = "once"

        let sent = await prompt.submit()
        #expect(!sent)
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.requests.filter { $0.method == "Send" }.count == 1)
        #expect(prompt.text == "once")
    }

    @Test func aMissingClientRefusesAndKeepsTheText() async throws {
        let defaults = TestDefaults()
        defer { defaults.remove() }

        let prompt = QuickPrompt(defaults: defaults.defaults)
        prompt.targetID = "c1"
        prompt.text = "kept"

        let sent = await prompt.submit()
        #expect(!sent)
        #expect(prompt.text == "kept")
        #expect(prompt.error != nil)
    }

    @Test func aSendGoesAsASteerAndACommandAsAPrompt() async throws {
        let defaults = TestDefaults()
        defer { defaults.remove() }

        let server = try await StubServer { _ in
            try .unary(Rafiki_V1_SendResponse())
        }
        let prompt = QuickPrompt(defaults: defaults.defaults)
        prompt.targetID = "c1"
        prompt.client = try client(server)

        prompt.text = "look at the build"
        #expect(await prompt.submit())
        #expect(prompt.text.isEmpty)
        #expect(prompt.error == nil)

        prompt.text = "/clear"
        #expect(await prompt.submit())
        #expect(prompt.text.isEmpty)

        let requests = try sends(server)
        #expect(requests.count == 2)
        #expect(requests[0].childID == "c1")
        #expect(requests[0].mode == .steer)
        #expect(requests[0].blocks.count == 1)
        #expect(requests[0].blocks[0].text.text == "look at the build")
        #expect(requests[1].childID == "c1")
        #expect(requests[1].mode == .prompt)
        #expect(requests[1].blocks.count == 1)
        #expect(requests[1].blocks[0].text.text == "/clear")
    }
}
