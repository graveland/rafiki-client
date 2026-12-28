import Foundation
import RafikiSDK
import Synchronization
import Testing

@testable import RafikiKit

private func group(
    _ section: String, kind: String, name: String = "", count: Int32 = 0, tokens: Int64 = 0,
    items: [Rafiki_V1_ContextItem] = []
) -> Rafiki_V1_ContextGroup {
    Rafiki_V1_ContextGroup.with {
        $0.section = section
        $0.kind = kind
        $0.name = name
        $0.count = count
        $0.bytes = tokens * 4
        $0.tokens = tokens
        $0.items = items
    }
}

private func item(_ name: String, count: Int32 = 1, tokens: Int64) -> Rafiki_V1_ContextItem {
    Rafiki_V1_ContextItem.with {
        $0.name = name
        $0.count = count
        $0.bytes = tokens * 4
        $0.tokens = tokens
    }
}

private func largest(_ ordinal: Int32, _ label: String, tokens: Int64)
    -> Rafiki_V1_ContextLargest
{
    Rafiki_V1_ContextLargest.with {
        $0.ordinal = ordinal
        $0.label = label
        $0.bytes = tokens * 4
        $0.tokens = tokens
    }
}

private func response(
    promptTokens: Int64 = 310_000,
    overheadTokens: Int64 = 270_000,
    contextWindow: Int32 = 1_000_000,
    groups: [Rafiki_V1_ContextGroup] = [],
    largest: [Rafiki_V1_ContextLargest] = [],
    warning: String = ""
) -> Rafiki_V1_GetContextBreakdownResponse {
    Rafiki_V1_GetContextBreakdownResponse.with {
        $0.promptTokens = promptTokens
        $0.overheadTokens = overheadTokens
        $0.contextWindow = contextWindow
        $0.groups = groups
        $0.largest = largest
        $0.warning = warning
    }
}

private struct Broken: LocalizedError {
    var errorDescription: String? { "The pipe is closed." }
}

@MainActor @Suite struct ContextBreakdownTests {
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

    private func store(_ daemon: StubServer) throws -> (ContextBreakdownStore, RafikiClient) {
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        return (ContextBreakdownStore(client: client), client)
    }

    @Test func mapsGroupsInOrderAndSharesThePrompt() {
        let breakdown = ContextBreakdown(
            response(
                groups: [
                    group(
                        "overhead", kind: "tools", name: "built-in", count: 181, tokens: 120_000,
                        items: [item("Read", tokens: 40_000), item("Bash", count: 3, tokens: 80_000)]),
                    group("overhead", kind: "system", count: 1, tokens: 20_000),
                    group("conversation", kind: "user", count: 12, tokens: 60_000),
                    group("conversation", kind: "tool-results", count: 8, tokens: 110_000),
                ],
                largest: [largest(392, "user", tokens: 500), largest(393, "thinking", tokens: 250)],
                warning: "Overhead grew by 40k since the last turn."))

        #expect(breakdown.promptTokens == 310_000)
        #expect(breakdown.overheadTokens == 270_000)
        #expect(breakdown.contextWindow == 1_000_000)
        #expect(breakdown.warning == "Overhead grew by 40k since the last turn.")
        #expect(breakdown.overhead.map(\.title) == ["built-in", "System prompt"])
        #expect(breakdown.conversation.map(\.title) == ["Your messages", "Tool results"])

        let tools = breakdown.overhead[0]
        #expect(tools.id == "overhead/tools/built-in")
        #expect(tools.detail == "181 tools")
        #expect(tools.tokens == 120_000)
        #expect(tools.tokensText == "~120k")
        #expect(abs(tools.share - 120_000.0 / 310_000.0) < 1e-9)
        #expect(tools.items.map(\.title) == ["Read", "Bash"])
        #expect(tools.items.map(\.tokensText) == ["~40k", "~80k"])
        #expect(tools.items.map(\.id) == ["Read", "Bash"])
        #expect(tools.items[1].count == 3)

        let system = breakdown.overhead[1]
        #expect(system.id == "overhead/system/")
        #expect(system.detail == "1")
        #expect(abs(system.share - 20_000.0 / 310_000.0) < 1e-9)

        #expect(breakdown.largest.map(\.title) == ["user", "thinking"])
        #expect(breakdown.largest.map(\.ordinal) == [392, 393])
        #expect(breakdown.largest.map(\.tokensText) == ["~500", "~250"])
    }

    @Test func everyKindHasItsTitle() {
        let titles: [(String, String)] = [
            ("system", "System prompt"), ("skills", "Skills listing"),
            ("instructions", "Instruction files"), ("agent-types", "Agent types"),
            ("mcp-instructions", "MCP instructions"), ("hooks", "Hooks"),
            ("user", "Your messages"), ("agent", "Agent text"), ("thinking", "Thinking"),
            ("tool-calls", "Tool calls"), ("tool-results", "Tool results"), ("images", "Images"),
            ("summary", "Compaction summary"), ("notices", "Notices"), ("other", "Other"),
        ]
        for (kind, title) in titles {
            #expect(ContextBreakdown.title(kind: kind, name: "") == title)
        }
        #expect(ContextBreakdown.title(kind: "tools", name: "github") == "github")
        #expect(ContextBreakdown.title(kind: "tools", name: "") == "tools")
    }

    @Test func anUnknownKindShowsAsItIs() {
        let breakdown = ContextBreakdown(
            response(groups: [group("conversation", kind: "widgets", count: 3, tokens: 1500)]))
        #expect(breakdown.conversation.map(\.title) == ["widgets"])
        #expect(breakdown.conversation.map(\.id) == ["conversation/widgets/"])
        #expect(breakdown.conversation.map(\.detail) == ["3"])
        #expect(breakdown.overhead.isEmpty)
    }

    @Test func zeroPromptTokensGiveNoShare() {
        let breakdown = ContextBreakdown(
            response(
                promptTokens: 0,
                groups: [group("overhead", kind: "tools", name: "built-in", count: 181, tokens: 5000)]))
        #expect(breakdown.overhead.map(\.share) == [0])
    }

    @Test func noWarningIsNil() {
        let breakdown = ContextBreakdown(response(warning: ""))
        #expect(breakdown.warning == nil)
    }

    @Test func entriesOfOneMessageHaveDistinctIDs() {
        let breakdown = ContextBreakdown(
            response(largest: [
                largest(392, "Bash", tokens: 500), largest(392, "Bash", tokens: 500),
                largest(392, "", tokens: 10), largest(392, "", tokens: 10),
            ]))
        #expect(breakdown.largest.map(\.title) == ["Bash", "Bash", "(unnamed)", "(unnamed)"])
        #expect(Set(breakdown.largest.map(\.id)).count == 4)
    }

    @Test func tokenTextIsATildeAndTheShortForm() {
        #expect(ContextBreakdown.tokensText(0) == "~0")
        #expect(ContextBreakdown.tokensText(900) == "~900")
        #expect(ContextBreakdown.tokensText(145_000) == "~145k")
        #expect(ContextBreakdown.tokensText(1_234_567) == "~1.2M")
    }

    @Test func unimplementedSaysTheServerDoesNotReportIt() async throws {
        let daemon = try await StubServer { _ in try .error(404, code: "unimplemented") }
        let (breakdown, client) = try store(daemon)
        defer { client.shutdown() }
        breakdown.load(childID: "a")
        #expect(
            await waitUntil {
                breakdown.state
                    == .failed("This server does not report context details. Update it to see them.")
            })
    }

    @Test func failedPreconditionShowsTheServersMessage() async throws {
        let daemon = try await StubServer { _ in
            var answer = try StubServer.Answer.error(400, code: "failed_precondition")
            answer.body = try JSONSerialization.data(withJSONObject: [
                "code": "failed_precondition", "message": "this agent has not completed a request yet",
            ])
            return answer
        }
        let (breakdown, client) = try store(daemon)
        defer { client.shutdown() }
        breakdown.load(childID: "a")
        #expect(
            await waitUntil {
                breakdown.state == .failed("this agent has not completed a request yet")
            })
    }

    @Test func otherFailuresKeepTheAppsErrorText() async throws {
        let daemon = try await StubServer { _ in try .error(500, code: "internal") }
        let (breakdown, client) = try store(daemon)
        defer { client.shutdown() }
        breakdown.load(childID: "a")
        #expect(await waitUntil { breakdown.state == .failed("internal") })
        #expect(ContextBreakdownStore.text(Broken()) == "The pipe is closed.")
        #expect(
            ContextBreakdownStore.text(RafikiError(.other(.internalError), message: ""))
                == "The context details did not load.")
    }

    @Test func aSlowFirstLoadDoesNotReplaceTheSecond() async throws {
        let gate = DispatchSemaphore(value: 0)
        let slowSeen = Mutex(false)
        let daemon = try await GatedServer { request in
            let asked = try request.message(Rafiki_V1_GetContextBreakdownRequest.self)
            if asked.childID == "slow" {
                slowSeen.withLock { $0 = true }
                gate.wait()
                return try .unary(response(promptTokens: 1))
            }
            return try .unary(response(promptTokens: 2))
        }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let breakdown = ContextBreakdownStore(client: client)

        breakdown.load(childID: "slow")
        #expect(await waitUntil { slowSeen.withLock { $0 } })
        #expect(breakdown.state == .loading)
        breakdown.load(childID: "fast")
        #expect(await waitUntil { breakdown.state == .loaded(ContextBreakdown(response(promptTokens: 2))) })

        gate.signal()
        try await Task.sleep(for: .milliseconds(150))
        #expect(breakdown.state == .loaded(ContextBreakdown(response(promptTokens: 2))))
    }
}
