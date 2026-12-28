import Foundation
import Network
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

/// A loopback server that handles each connection on a concurrent queue, so a handler may hold one
/// answer while another request is served.
private final class BreakdownServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "breakdown", attributes: .concurrent)
    private let handler: @Sendable (StubServer.Request) throws -> StubServer.Answer

    init(_ handler: @escaping @Sendable (StubServer.Request) throws -> StubServer.Answer)
        async
        throws
    {
        self.handler = handler
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state {
                    listener.stateUpdateHandler = nil
                    ready.resume()
                }
            }
            listener.start(queue: queue)
        }
    }

    deinit { listener.cancel() }

    var url: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) {
            [weak self] data, _, done, error in
            guard let self else { return }
            let buffer = buffer + (data ?? Data())
            if let request = Self.parse(buffer) {
                self.respond(connection, request)
            } else if !done && error == nil {
                self.read(connection, buffer)
            }
        }
    }

    private static func parse(_ buffer: Data) -> StubServer.Request? {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)),
            let head = String(data: buffer[..<end.lowerBound], encoding: .utf8)
        else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let body = Data(buffer[end.upperBound...])
        guard body.count >= Int(headers["content-length"] ?? "0")! else { return nil }
        let path = lines[0].split(separator: " ")[1]
        return StubServer.Request(
            method: String(path.split(separator: "/").last ?? ""), headers: headers, body: body)
    }

    private func respond(_ connection: NWConnection, _ request: StubServer.Request) {
        let answer = (try? handler(request)) ?? .proxyError(500)
        var head = "HTTP/1.1 \(answer.status) Stub\r\nConnection: close\r\n"
        for (name, value) in answer.headers { head += "\(name): \(value)\r\n" }
        connection.send(
            content: Data((head + "\r\n").utf8) + answer.body,
            contentContext: answer.close ? .finalMessage : .defaultMessage,
            isComplete: answer.close,
            completion: .contentProcessed { _ in connection.cancel() })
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
        let daemon = try await BreakdownServer { request in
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
