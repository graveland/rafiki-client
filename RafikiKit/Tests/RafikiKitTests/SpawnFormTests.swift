import Foundation
import Network
import RafikiSDK
import SwiftProtobuf
import Synchronization
import Testing

@testable import RafikiKit

private struct TestDefaults {
    let suite: String
    let defaults: UserDefaults

    init() {
        suite = "SpawnFormTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            fatalError("cannot open a defaults suite")
        }
        self.defaults = defaults
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
    }
}

/// A loopback server that handles each connection on a concurrent queue, so a
/// handler may hold one answer while another request is served.
final class GatedServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "gated.spawn", attributes: .concurrent)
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

private func preset(_ name: String, kind: String) -> Rafiki_V1_PresetRow {
    Rafiki_V1_PresetRow.with {
        $0.name = name
        $0.kind = kind
    }
}

private func model(_ id: String) -> Rafiki_V1_ModelRow {
    Rafiki_V1_ModelRow.with {
        $0.id = id
        $0.name = id
    }
}

private func executor(
    _ id: String,
    eligible: Bool = true,
    connected: Bool = true,
    reason: String = "",
    roots: [String] = []
) -> Rafiki_V1_ExecutorRow {
    Rafiki_V1_ExecutorRow.with {
        $0.id = id
        $0.machine = id
        $0.eligible = eligible
        $0.connected = connected
        $0.reason = reason
        $0.roots = roots
    }
}

private func lists(
    presets: [Rafiki_V1_PresetRow] = [],
    models: [Rafiki_V1_ModelRow] = [],
    executors: [Rafiki_V1_ExecutorRow] = []
) -> @Sendable (StubServer.Request) throws -> StubServer.Answer {
    { request in
        switch request.method {
        case "ListPresets":
            return try .unary(
                Rafiki_V1_ListPresetsResponse.with { $0.rows = presets })
        case "ListModels":
            return try .unary(
                Rafiki_V1_ListModelsResponse.with { $0.models = models })
        case "ListExecutors":
            return try .unary(
                Rafiki_V1_ListExecutorsResponse.with { $0.rows = executors })
        default:
            return .proxyError(500)
        }
    }
}

@MainActor
@Suite struct SpawnFormTests {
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

    @Test func aPresetSetsTheKind() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await StubServer(lists(presets: [preset("review", kind: "claude")]))
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: fixture.defaults, server: UUID())
        await form.load()
        #expect(form.effectiveKind == "fundi")
        form.kind = "claude"
        #expect(form.effectiveKind == "claude")
        form.preset = "review"
        #expect(form.effectiveKind == "claude")
        form.preset = nil
        #expect(form.effectiveKind == "claude")
        form.kind = "fundi"
        #expect(form.effectiveKind == "fundi")
    }

    @Test func aFundiAgentNeedsAModel() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        var pinned = preset("pinned", kind: "fundi")
        pinned.model = "x/pinned"
        let server = try await StubServer(
            lists(presets: [pinned, preset("open", kind: "fundi")], models: [model("x/a")]))
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: fixture.defaults, server: UUID())
        await form.load()
        form.cwd = "/work"
        #expect(form.problem == "Choose a model." && form.emptyModelTitle == nil)
        #expect(form.modelTitle == "Choose")
        form.model = "x/a"
        #expect(form.problem == nil)
        form.preset = "pinned"
        #expect(form.problem == nil && form.modelTitle == "From preset: x/pinned")
        form.preset = "open"
        #expect(form.problem == "Choose a model.")
        form.preset = nil
        form.kind = "claude"
        #expect(form.problem == nil && form.modelTitle == "Default")
    }

    @Test func changingKindDropsWhatIsNotOffered() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await StubServer { request in
            switch request.method {
            case "ListPresets":
                return try .unary(Rafiki_V1_ListPresetsResponse())
            case "ListModels":
                let body = try request.message(Rafiki_V1_ListModelsRequest.self)
                let rows =
                    body.kind == "claude"
                    ? [model("shared"), model("claude-only")]
                    : [model("shared"), model("fundi-only")]
                return try .unary(Rafiki_V1_ListModelsResponse.with { $0.models = rows })
            case "ListExecutors":
                let body = try request.message(Rafiki_V1_ListExecutorsRequest.self)
                let rows = body.kind == "claude" ? [executor("claude-exec")] : [executor("fundi-exec")]
                return try .unary(Rafiki_V1_ListExecutorsResponse.with { $0.rows = rows })
            default:
                return .proxyError(500)
            }
        }
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: fixture.defaults, server: UUID())
        await form.load()
        #expect(form.models.map(\.id) == ["shared", "fundi-only"])
        #expect(form.executors.map(\.id) == ["fundi-exec"])
        form.model = "shared"
        form.executorID = "fundi-exec"
        form.kind = "claude"
        #expect(
            await waitUntil {
                form.models.map(\.id) == ["shared", "claude-only"]
                    && form.executors.map(\.id) == ["claude-exec"]
            })
        #expect(form.model == "shared")
        #expect(form.executorID == "fundi-exec")
        form.cwd = "/work"
        form.model = "m"
        #expect(form.problem != nil)
        form.executorID = nil
        #expect(form.problem == nil)
        form.model = "claude-only"
        form.kind = "fundi"
        #expect(await waitUntil { form.models.map(\.id) == ["shared", "fundi-only"] })
        #expect(form.model == "")
    }

    @Test func aForkIsFundiWithTheOldModelAndLeavesTheLastUseAlone() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let captured = Mutex<[Rafiki_V1_SpawnRequest]>([])
        let answer = lists(
            presets: [preset("review", kind: "claude")],
            models: [model("anthropic/opus"), model("openrouter/anthropic/opus"), model("x/other")])
        let server = try await StubServer { request in
            guard request.method == "Spawn" else { return try answer(request) }
            let body = try request.message(Rafiki_V1_SpawnRequest.self)
            captured.withLock { $0.append(body) }
            return try .unary(Rafiki_V1_SpawnResponse.with { $0.childID = "c1" })
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let id = UUID()
        let last = SpawnForm(client: client, defaults: fixture.defaults, server: id)
        last.kind = "claude"
        last.cwd = "/last"
        await last.submit()

        var source = ForkSource(childID: "c_old", title: "old", model: "opus")
        source.cursor = "m:7"
        let form = SpawnForm(client: client, defaults: fixture.defaults, server: id, fork: source)
        #expect(form.effectiveKind == "fundi" && form.name == "old" && form.preset == nil)
        await form.load()
        #expect(form.model == "anthropic/opus")
        form.cwd = "/work"
        await form.submit()
        let request = try #require(captured.withLock { $0.last })
        #expect(request.model == "anthropic/opus")
        #expect(request.forkFrom.childID == "c_old" && request.forkFrom.cursor == "m:7")
        #expect(request.kind == "fundi" && !request.presetKindOverride)

        let seat = SpawnForm(client: client, defaults: fixture.defaults, server: id, fork: source)
        await seat.load()
        seat.preset = "review"
        seat.model = "x/other"
        seat.cwd = "/work"
        await seat.submit()
        let second = try #require(captured.withLock { $0.last })
        #expect(second.preset == "review" && second.kind == "fundi" && second.presetKindOverride)

        let next = SpawnForm(client: client, defaults: fixture.defaults, server: id)
        #expect(next.kind == "claude" && next.preset == nil && next.cwd == "/last")
    }

    @Test func aForkOfAClosedAgentStartsFromItsRecord() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let captured = Mutex<[Rafiki_V1_SpawnRequest]>([])
        let answer = lists(
            presets: [preset("review", kind: "claude")], models: [model("anthropic/opus")],
            executors: [executor("e1"), executor("e2")])
        let server = try await StubServer { request in
            switch request.method {
            case "GetChild":
                let ask = try request.message(Rafiki_V1_GetChildRequest.self)
                guard ask.includeClosed else { return try .error(403, code: "permission_denied") }
                return try .unary(
                    Rafiki_V1_GetChildResponse.with {
                        $0.child.childID = ask.childID
                        $0.child.kind = "claude"
                        $0.child.model = "opus"
                        $0.child.cwd = "/old"
                        $0.child.maxCost = 5
                        $0.child.parentChildID = "c_parent"
                        $0.child.executorSet.items = ["e1"]
                        $0.child.secretSet = ["github"]
                        $0.child.labels = [
                            "rafiki/preset": "review", "team": "blue", "rafiki/executor": "e1",
                        ]
                    })
            case "Spawn":
                let body = try request.message(Rafiki_V1_SpawnRequest.self)
                captured.withLock { $0.append(body) }
                return try .unary(Rafiki_V1_SpawnResponse.with { $0.childID = "c1" })
            default: return try answer(request)
            }
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let source = ForkSource(childID: "c_old", title: "old", model: "opus")
        let form = SpawnForm(client: client, defaults: fixture.defaults, server: UUID(), fork: source)
        #expect(form.problem != nil)
        await form.load()
        #expect(form.cwd == "/old" && form.preset == "review" && form.model == "anthropic/opus")
        #expect(form.budget == "5" && form.executorID == "e1" && form.problem == nil)
        await form.submit()
        let same = try #require(captured.withLock { $0.last })
        #expect(same.forkFrom.childID == "c_old" && same.kind == "fundi" && same.presetKindOverride)
        #expect(same.preset == "review" && same.maxCost == 5 && same.executors == ["e1"])
        #expect(same.secrets.items == ["github"] && same.labels == ["team": "blue"])
        #expect(same.parentChildID.isEmpty)

        let other = SpawnForm(client: client, defaults: fixture.defaults, server: UUID(), fork: source)
        other.cwd = "/typed"
        await other.load()
        #expect(other.cwd == "/typed")
        other.preset = nil
        other.model = "anthropic/opus"
        other.executorID = "e2"
        await other.submit()
        let changed = try #require(captured.withLock { $0.last })
        #expect(changed.cwd == "/typed" && changed.executors == ["e2"] && changed.homeExecutor.isEmpty)
        #expect(changed.preset.isEmpty && !changed.presetKindOverride && !changed.hasMaxCost)
    }

    @Test func theModelOfAForkIsFoundWithoutItsProvider() {
        #expect(SpawnForm.listed("a/b", in: ["a/b", "x/a/b"]) == "a/b")
        #expect(SpawnForm.listed("b", in: ["x/b"]) == "x/b")
        #expect(SpawnForm.listed("b", in: ["x/b", "y/b"]) == nil)
        #expect(SpawnForm.listed("", in: ["x/"]) == nil)
    }

    @Test func aSlowOldListIsIgnored() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let gate = DispatchSemaphore(value: 0)
        let claudeSeen = Mutex(false)
        let server = try await GatedServer { request in
            switch request.method {
            case "ListPresets":
                return try .unary(Rafiki_V1_ListPresetsResponse())
            case "ListModels":
                let body = try request.message(Rafiki_V1_ListModelsRequest.self)
                if body.kind == "claude" {
                    claudeSeen.withLock { $0 = true }
                    gate.wait()
                    return try .unary(
                        Rafiki_V1_ListModelsResponse.with { $0.models = [model("claude-model")] })
                }
                return try .unary(
                    Rafiki_V1_ListModelsResponse.with { $0.models = [model("fundi-model")] })
            case "ListExecutors":
                return try .unary(Rafiki_V1_ListExecutorsResponse())
            default:
                return .proxyError(500)
            }
        }
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: fixture.defaults, server: UUID())
        form.kind = "claude"
        #expect(await waitUntil { claudeSeen.withLock { $0 } })
        form.kind = "fundi"
        #expect(await waitUntil { form.models.map(\.id) == ["fundi-model"] })
        gate.signal()
        try await Task.sleep(for: .milliseconds(250))
        #expect(form.models.map(\.id) == ["fundi-model"])
    }

    @Test func theRequestCarriesOnlyWhatWasTyped() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let captured = Mutex<[Rafiki_V1_SpawnRequest]>([])
        let server = try await StubServer { request in
            switch request.method {
            case "ListPresets":
                return try .unary(
                    Rafiki_V1_ListPresetsResponse.with { $0.rows = [preset("review", kind: "claude")] })
            case "ListModels":
                return try .unary(Rafiki_V1_ListModelsResponse())
            case "ListExecutors":
                return try .unary(
                    Rafiki_V1_ListExecutorsResponse.with { $0.rows = [executor("exec-1")] })
            case "Spawn":
                let body = try request.message(Rafiki_V1_SpawnRequest.self)
                captured.withLock { $0.append(body) }
                return try .unary(Rafiki_V1_SpawnResponse.with { $0.childID = "c1" })
            default:
                return .proxyError(500)
            }
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let bare = SpawnForm(client: client, defaults: fixture.defaults, server: UUID())
        bare.cwd = "/work"
        bare.model = "m"
        await bare.submit()
        let first = try #require(captured.withLock { $0.first })
        #expect(first.cwd == "/work")
        #expect(first.kind == "fundi")
        #expect(first.preset == "")
        #expect(first.name == "")
        #expect(first.model == "m")
        #expect(first.executors.isEmpty)
        #expect(!first.hasMaxCost)
        #expect(server.requests.filter { $0.method == "Send" }.isEmpty)

        let full = SpawnForm(client: client, defaults: fixture.defaults, server: UUID())
        await full.load()
        full.preset = "review"
        full.cwd = "/work/project"
        full.name = "builder"
        full.model = "anthropic/model"
        full.executorID = "exec-1"
        full.budget = "25"
        await full.submit()
        let second = try #require(captured.withLock { $0.count == 2 ? $0[1] : nil })
        #expect(second.cwd == "/work/project")
        #expect(second.preset == "review")
        #expect(second.kind == "")
        #expect(second.name == "builder")
        #expect(second.model == "anthropic/model")
        #expect(second.executors == ["exec-1"])
        #expect(second.hasMaxCost)
        #expect(second.maxCost == 25)
    }

    @Test func zeroAndNonsenseBudgetsAreRefused() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await StubServer(lists())
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: fixture.defaults, server: UUID())
        form.cwd = "/work"
        form.model = "m"
        for text in ["0", "0.0", "-5", "abc", "1..2", "NaN", "inf"] {
            form.budget = text
            #expect(form.problem != nil, "\(text)")
        }
        form.budget = "0"
        #expect(form.problem?.lowercased().contains("empty") == true)
        await form.submit()
        #expect(server.requests.filter { $0.method == "Spawn" }.isEmpty)
        for text in ["", "5", "12.5"] {
            form.budget = text
            #expect(form.problem == nil, "\(text)")
        }
        form.budget = "0"
        form.cwd = ""
        form.model = "m"
        #expect(form.problem != nil)
        form.cwd = "relative/path"
        form.model = "m"
        #expect(form.problem != nil)
        form.cwd = "/work"
        form.model = "m"
        form.budget = ""
        #expect(form.problem == nil)
    }

    @Test(arguments: [(false, false, true), (true, false, false), (false, true, false)])
    func theFormFinishesOnlyWithNothingToTell(warns: Bool, promptFails: Bool, finishes: Bool) async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await StubServer { request in
            switch request.method {
            case "Spawn":
                return try .unary(
                    Rafiki_V1_SpawnResponse.with {
                        $0.childID = "c1"
                        $0.warnings = warns ? ["no home executor"] : []
                    })
            case "Send":
                return promptFails
                    ? try .error(503, code: "unavailable") : try .unary(Rafiki_V1_SendResponse())
            default:
                return .proxyError(500)
            }
        }
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: fixture.defaults, server: UUID())
        form.cwd = "/work"
        form.model = "m"
        form.prompt = "hello"
        #expect(form.finishedChildID == nil)
        await form.submit()
        #expect(form.spawned?.childID == "c1")
        #expect(form.finishedChildID == (finishes ? "c1" : nil))
    }

    @Test func aFailedPromptDoesNotSpawnAgain() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let spawnCount = Mutex(0)
        let sendCount = Mutex(0)
        let sent = Mutex<Rafiki_V1_SendRequest?>(nil)
        let server = try await StubServer { request in
            switch request.method {
            case "Spawn":
                spawnCount.withLock { $0 += 1 }
                return try .unary(
                    Rafiki_V1_SpawnResponse.with {
                        $0.childID = "c1"
                        $0.warnings = ["no home executor"]
                    })
            case "Send":
                let count = sendCount.withLock {
                    $0 += 1
                    return $0
                }
                let body = try request.message(Rafiki_V1_SendRequest.self)
                sent.withLock { $0 = body }
                if count == 1 {
                    return try .error(503, code: "unavailable")
                }
                return try .unary(Rafiki_V1_SendResponse())
            default:
                return .proxyError(500)
            }
        }
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: fixture.defaults, server: UUID())
        form.cwd = "/work"
        form.model = "m"
        form.prompt = "hello"
        await form.submit()
        #expect(spawnCount.withLock { $0 } == 1)
        #expect(sendCount.withLock { $0 } == 1)
        #expect(form.spawned?.childID == "c1")
        #expect(form.spawned?.warnings == ["no home executor"])
        #expect(
            form.spawned?.promptError
                == "The prompt may have been sent. Trying again may send it twice.")
        #expect(form.prompt == "hello")
        let first = try #require(sent.withLock { $0 })
        #expect(first.childID == "c1")
        #expect(first.mode == .prompt)
        #expect(first.blocks.first?.text.text == "hello")
        await form.retryPrompt()
        #expect(spawnCount.withLock { $0 } == 1)
        #expect(sendCount.withLock { $0 } == 2)
        #expect(form.spawned?.promptError == nil)
        await form.submit()
        #expect(spawnCount.withLock { $0 } == 1)
    }

    @Test func aTimedOutPromptWarnsItMayHaveBeenSent() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await StubServer { request in
            switch request.method {
            case "Spawn":
                return try .unary(Rafiki_V1_SpawnResponse.with { $0.childID = "c1" })
            case "Send":
                return try .error(504, code: "deadline_exceeded")
            default:
                return .proxyError(500)
            }
        }
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: fixture.defaults, server: UUID())
        form.cwd = "/work"
        form.model = "m"
        form.prompt = "hello"
        await form.submit()
        #expect(
            form.spawned?.promptError
                == "The prompt may have been sent. Trying again may send it twice.")
    }

    @Test func aLostSpawnIsNotRetried() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let cases: [(Int, String, Int)] = [
            (503, "unavailable", 0),
            (504, "deadline_exceeded", 0),
            (499, "canceled", 0),
        ]
        for (status, code, _) in cases {
            let spawnCount = Mutex(0)
            let server = try await StubServer { request in
                guard request.method == "Spawn" else { return .proxyError(500) }
                spawnCount.withLock { $0 += 1 }
                return try .error(status, code: code)
            }
            let form = SpawnForm(
                client: try RafikiClient(baseURL: server.url, token: "t"),
                defaults: fixture.defaults, server: UUID())
            form.cwd = "/work"
            form.model = "m"
            await form.submit()
            #expect(
                form.error
                    == "The agent may have been created. Check the list before trying again.")
            #expect(form.spawned == nil)
            #expect(spawnCount.withLock { $0 } == 1)
            try await Task.sleep(for: .milliseconds(150))
            #expect(spawnCount.withLock { $0 } == 1)
        }
    }

    @Test func submitTwiceSpawnsOnce() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let gate = DispatchSemaphore(value: 0)
        let spawnSeen = Mutex(false)
        let spawnCount = Mutex(0)
        let server = try await GatedServer { request in
            guard request.method == "Spawn" else { return .proxyError(500) }
            spawnCount.withLock { $0 += 1 }
            spawnSeen.withLock { $0 = true }
            gate.wait()
            return try .unary(Rafiki_V1_SpawnResponse.with { $0.childID = "c1" })
        }
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: fixture.defaults, server: UUID())
        form.cwd = "/work"
        form.model = "m"
        let first = Task { await form.submit() }
        #expect(await waitUntil { spawnSeen.withLock { $0 } && form.isSpawning })
        await form.submit()
        gate.signal()
        await first.value
        #expect(spawnCount.withLock { $0 } == 1)
        #expect(form.spawned?.childID == "c1")
        await form.submit()
        #expect(spawnCount.withLock { $0 } == 1)
    }

    @Test func oneFailedListLeavesTheOthers() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await StubServer { request in
            switch request.method {
            case "ListPresets":
                return try .unary(
                    Rafiki_V1_ListPresetsResponse.with { $0.rows = [preset("review", kind: "fundi")] })
            case "ListModels":
                return try .error(500, code: "internal")
            case "ListExecutors":
                return try .unary(
                    Rafiki_V1_ListExecutorsResponse.with { $0.rows = [executor("exec-1")] })
            default:
                return .proxyError(500)
            }
        }
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: fixture.defaults, server: UUID())
        await form.load()
        #expect(form.presets.map(\.name) == ["review"])
        #expect(form.models.isEmpty)
        #expect(form.executors.map(\.id) == ["exec-1"])
        #expect(form.loadError != nil)
    }

    @Test func recentDirectoriesArePerServer() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await StubServer { request in
            guard request.method == "Spawn" else { return .proxyError(500) }
            return try .unary(Rafiki_V1_SpawnResponse.with { $0.childID = "c1" })
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let serverA = UUID()
        let serverB = UUID()
        let failedServer = try await StubServer { request in
            guard request.method == "Spawn" else { return .proxyError(500) }
            return try .error(500, code: "internal")
        }
        let failing = SpawnForm(
            client: try RafikiClient(baseURL: failedServer.url, token: "t"),
            defaults: fixture.defaults, server: serverA)
        failing.cwd = "/failed"
        await failing.submit()
        #expect(failing.recentDirectories.isEmpty)

        for index in 1...10 {
            let form = SpawnForm(
                client: client, defaults: fixture.defaults, server: serverA)
            form.cwd = "/dir\(index)"
            form.model = "m"
            await form.submit()
            #expect(form.recentDirectories.first == "/dir\(index)")
        }
        let loadedA = SpawnForm(
            client: client, defaults: fixture.defaults, server: serverA)
        #expect(loadedA.recentDirectories.count == 8)
        #expect(loadedA.recentDirectories.first == "/dir10")
        #expect(loadedA.recentDirectories.last == "/dir3")
        #expect(!loadedA.recentDirectories.contains("/failed"))
        let loadedB = SpawnForm(
            client: client, defaults: fixture.defaults, server: serverB)
        #expect(loadedB.recentDirectories.isEmpty)
    }

    @Test func anUnsentPromptNeedsDiscardConfirmation() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let sends = Mutex(0)
        let server = try await StubServer { request in
            switch request.method {
            case "Spawn":
                return try .unary(Rafiki_V1_SpawnResponse.with { $0.childID = "c1" })
            case "Send":
                let count = sends.withLock {
                    $0 += 1
                    return $0
                }
                if count == 1 { return try .error(403, code: "permission_denied") }
                return try .unary(Rafiki_V1_SendResponse())
            default:
                return .proxyError(500)
            }
        }
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: fixture.defaults, server: UUID())
        form.prompt = "  \n "
        #expect(!form.hasUnsentPrompt)
        #expect(!form.blocksDismissal)
        form.prompt = "hello"
        #expect(form.hasUnsentPrompt)
        #expect(form.blocksDismissal)
        form.cwd = "/work"
        form.model = "m"
        await form.submit()
        #expect(form.spawned?.promptError != nil)
        #expect(form.hasUnsentPrompt)
        #expect(form.blocksDismissal)
        await form.retryPrompt()
        #expect(form.spawned?.promptError == nil)
        #expect(!form.hasUnsentPrompt)
        #expect(!form.blocksDismissal)
    }
}

private let defaultClaudeTools = ["Skill", "WebSearch", "WebFetch", "TaskStop"]

private func claudeAnswer(
    servers: [String]? = ["claude_docs"], tools: [String]? = defaultClaudeTools,
    source: String = "default", machine: String = "", full: Bool = false
) -> Rafiki_V1_ListClaudeToolsResponse {
    .with {
        if full {
            $0.servers = [
                .with {
                    $0.name = "claude_docs"
                    $0.shortName = "claude_docs"
                    $0.status = "connected"
                    $0.tools = [
                        .with {
                            $0.name = "search"
                            $0.bytes = 400
                        }
                    ]
                },
                .with {
                    $0.name = "claude_ai_Linear"
                    $0.shortName = "linear"
                    $0.status = "connected"
                    $0.tools = [
                        .with {
                            $0.name = "list"
                            $0.bytes = 400
                        },
                        .with {
                            $0.name = "create"
                            $0.bytes = 800
                        },
                    ]
                },
            ]
            $0.builtins = defaultClaudeTools.map { name in
                .with {
                    $0.name = name
                    $0.bytes = 400
                }
            }
        }
        if let servers { $0.chosenMcpServers.items = servers }
        if let tools { $0.chosenTools.items = tools }
        $0.choiceSource = source
        $0.machine = machine
    }
}

@MainActor
@Suite struct SpawnClaudeToolsTests {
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

    private func claudeServer(
        presets: [Rafiki_V1_PresetRow] = [],
        executors: [Rafiki_V1_ExecutorRow] = [executor("e1")],
        answer: @escaping @Sendable (Rafiki_V1_ListClaudeToolsRequest) throws -> StubServer.Answer
    ) async throws -> StubServer {
        let plain = lists(
            presets: presets, models: [model("anthropic/claude"), model("m")], executors: executors)
        return try await StubServer { request in
            switch request.method {
            case "ListClaudeTools":
                let ask = try request.message(Rafiki_V1_ListClaudeToolsRequest.self)
                return try answer(ask)
            case "Spawn":
                return try .unary(Rafiki_V1_SpawnResponse.with { $0.childID = "c1" })
            default:
                return try plain(request)
            }
        }
    }

    private func open(_ server: StubServer, fixture: TestDefaults, id: UUID = UUID()) async throws
        -> SpawnForm
    {
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"), defaults: fixture.defaults,
            server: id)
        await form.load()
        return form
    }

    private func loadListing(_ form: SpawnForm) async throws -> ClaudeToolListing {
        let target = try #require(form.claudeListingTarget)
        let store = ClaudeToolStore(client: form.client)
        store.load(target: target)
        #expect(
            await waitUntil {
                if case .loaded = store.state { return true } else { return false }
            })
        guard case .loaded(let listing) = store.state else {
            throw StubListError.noListing
        }
        return listing
    }

    private enum StubListError: Error { case noListing }

    private func spawnRequests(_ server: StubServer) throws -> [Rafiki_V1_SpawnRequest] {
        try server.requests.filter { $0.method == "Spawn" }
            .map { try $0.message(Rafiki_V1_SpawnRequest.self) }
    }

    private func listRequests(_ server: StubServer) throws -> [Rafiki_V1_ListClaudeToolsRequest] {
        try server.requests.filter { $0.method == "ListClaudeTools" }
            .map { try $0.message(Rafiki_V1_ListClaudeToolsRequest.self) }
    }

    @Test func theRowShowsTheDaemonsChoiceForAClaudeAgentOnly() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer { ask in
            try .unary(ask.choiceOnly ? claudeAnswer() : claudeAnswer(full: true))
        }
        let client = try RafikiClient(baseURL: server.url, token: "t")
        let form = SpawnForm(client: client, defaults: fixture.defaults, server: UUID())
        await form.load()
        #expect(!form.showsClaudeToolsRow && form.claudeToolsSummary.isEmpty)
        form.kind = "claude"
        #expect(form.showsClaudeToolsRow)
        #expect(await waitUntil { form.claudeChoice != nil })
        #expect(form.claudeToolsSummary == "Default: claude_docs, 4 built-in")
        #expect(form.claudeMachine == "this machine")
        #expect(!form.claudeNeedsNewerServer)
        #expect(form.claudeResetTitle == "Use default")

        let fork = SpawnForm(
            client: client, defaults: fixture.defaults, server: UUID(),
            fork: ForkSource(childID: "c_old", title: "old", model: "opus"))
        #expect(!fork.showsClaudeToolsRow && fork.claudeToolsSummary.isEmpty)
    }

    @Test func aPresetNamesItselfAndTheMachine() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer(presets: [preset("seat", kind: "claude")]) { ask in
            if ask.choiceOnly {
                return try .unary(
                    claudeAnswer(
                        servers: ["linear"], tools: nil, source: "preset", machine: "tools-machine"))
            }
            return try .unary(claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.preset = "seat"
        #expect(await waitUntil { form.claudeChoice?.servers == ["linear"] })
        #expect(form.claudeToolsSummary == "Preset: linear, all built-in")
        #expect(form.claudeMachine == "tools-machine")
        #expect(form.claudeResetTitle == "Use preset")
    }

    @Test func anAnswerForOlderValuesIsIgnored() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let gate = DispatchSemaphore(value: 0)
        let first = Mutex(true)
        let server = try await GatedServer { request in
            switch request.method {
            case "ListPresets": return try .unary(Rafiki_V1_ListPresetsResponse())
            case "ListModels": return try .unary(Rafiki_V1_ListModelsResponse())
            case "ListExecutors": return try .unary(Rafiki_V1_ListExecutorsResponse())
            case "ListClaudeTools":
                let isFirst = first.withLock { value in
                    defer { value = false }
                    return value
                }
                if isFirst {
                    gate.wait()
                    return try .unary(claudeAnswer(servers: ["old"]))
                }
                return try .unary(claudeAnswer(servers: ["new"]))
            default: return .proxyError(500)
            }
        }
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: fixture.defaults, server: UUID())
        await form.load()
        form.kind = "claude"
        #expect(await waitUntil { first.withLock { !$0 } })
        form.cwd = "/new"
        #expect(await waitUntil { form.claudeChoice?.servers == ["new"] })
        gate.signal()
        try await Task.sleep(for: .milliseconds(200))
        #expect(form.claudeChoice?.servers == ["new"])
        #expect(form.claudeToolsSummary == "Default: new, 4 built-in")
    }

    @Test func anUnchangedChecklistSendsNeitherList() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer { ask in
            try .unary(ask.choiceOnly ? claudeAnswer() : claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.kind = "claude"
        form.cwd = "/work"
        form.model = "m"
        #expect(await waitUntil { form.claudeChoice != nil })
        let listing = try await loadListing(form)
        form.adoptClaudeListing(listing)
        #expect(form.claudeSelection != nil)
        #expect(form.claudeSelection?.serversToSend == nil)
        #expect(form.claudeSelection?.toolsToSend == nil)
        #expect(await form.confirmClaudeTools())
        #expect(form.claudeToolsSummary == "Default: claude_docs, 4 built-in")
        await form.submit()
        let spawn = try #require(try spawnRequests(server).last)
        #expect(!spawn.hasClaudeMcpServers && !spawn.hasClaudeTools)
        let asks = try listRequests(server)
        let full = try #require(asks.first { !$0.choiceOnly })
        #expect(full.hasSpawn && full.spawn.cwd == "/work" && full.spawn.kind == "claude")
        #expect(full.spawn.model == "m")
        #expect(!full.spawn.hasClaudeMcpServers && !full.spawn.hasClaudeTools)
        #expect(spawn.cwd == full.spawn.cwd && spawn.kind == full.spawn.kind)
        #expect(spawn.model == full.spawn.model)
        let choice = try #require(asks.first { $0.choiceOnly })
        #expect(choice.hasSpawn && choice.spawn.cwd == "/work" && choice.spawn.kind == "claude")
    }

    @Test func oneChangedListSendsThatOneOnly() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer { ask in
            try .unary(ask.choiceOnly ? claudeAnswer() : claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.kind = "claude"
        form.cwd = "/work"
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(form.claudeSelection?.serversToSend == ["claude_docs", "linear"])
        #expect(form.claudeSelection?.toolsToSend == nil)
        #expect(await form.confirmClaudeTools())
        #expect(form.claudeToolsSummary == "claude_docs, linear, 4 built-in")
        if case .planned(let planned)? = form.claudeListingTarget {
            #expect(planned.hasClaudeMcpServers)
            #expect(planned.claudeMcpServers.items == ["claude_docs", "linear"])
            #expect(!planned.hasClaudeTools)
        } else {
            Issue.record("expected a planned listing")
        }
        await form.submit()
        let spawn = try #require(try spawnRequests(server).last)
        #expect(spawn.hasClaudeMcpServers)
        #expect(spawn.claudeMcpServers.items == ["claude_docs", "linear"])
        #expect(!spawn.hasClaudeTools)
    }

    @Test func changingOnlyTheBuiltinsSendsOnlyThem() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer { ask in
            try .unary(ask.choiceOnly ? claudeAnswer() : claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.kind = "claude"
        form.cwd = "/work"
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchBuiltin("TaskStop", chosen: false)
        #expect(form.claudeSelection?.serversToSend == nil)
        #expect(
            form.claudeSelection?.toolsToSend == ["Skill", "WebSearch", "WebFetch"])
        #expect(await form.confirmClaudeTools())
        #expect(form.claudeToolsSummary == "claude_docs, 3 built-in")
        await form.submit()
        let spawn = try #require(try spawnRequests(server).last)
        #expect(!spawn.hasClaudeMcpServers)
        #expect(spawn.hasClaudeTools)
        #expect(spawn.claudeTools.items == ["Skill", "WebSearch", "WebFetch"])
    }

    @Test func anExplicitNoneIsSentAsEmptyNotAbsent() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer { ask in
            try .unary(ask.choiceOnly ? claudeAnswer() : claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.kind = "claude"
        form.cwd = "/work"
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchBuiltins(false)
        #expect(form.claudeSelection?.toolsToSend == [])
        #expect(await form.confirmClaudeTools())
        await form.submit()
        let spawn = try #require(try spawnRequests(server).last)
        #expect(!spawn.hasClaudeMcpServers)
        #expect(spawn.hasClaudeTools && spawn.claudeTools.items.isEmpty)
    }

    @Test func useDefaultGoesBackToTheDaemonsChoice() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer { ask in
            try .unary(ask.choiceOnly ? claudeAnswer() : claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.kind = "claude"
        form.cwd = "/work"
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(await form.confirmClaudeTools())
        #expect(form.claudeToolsSummary == "claude_docs, linear, 4 built-in")
        form.resetClaudeTools()
        #expect(form.claudeToolsSummary == "Default: claude_docs, 4 built-in")
        #expect(form.claudeSelection?.serversToSend == nil)
        await form.submit()
        let spawn = try #require(try spawnRequests(server).last)
        #expect(!spawn.hasClaudeMcpServers && !spawn.hasClaudeTools)
    }

    @Test func closingDiscardsWhatWasChangedInTheChecklist() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer { ask in
            try .unary(ask.choiceOnly ? claudeAnswer() : claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.kind = "claude"
        form.cwd = "/work"
        #expect(await waitUntil { form.claudeChoice != nil })
        let listing = try await loadListing(form)
        form.adoptClaudeListing(listing)
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(await form.confirmClaudeTools())
        #expect(form.claudeToolsSummary == "claude_docs, linear, 4 built-in")

        form.adoptClaudeListing(listing)
        form.claudeSelection?.switchBuiltin("Skill", chosen: false)
        #expect(form.claudeBlocksDismissal)
        form.discardClaudeTools()
        #expect(!form.claudeBlocksDismissal)
        #expect(form.claudeSelection?.serversToSend == ["claude_docs", "linear"])
        #expect(form.claudeSelection?.toolsToSend == nil)
        #expect(form.claudeToolsSummary == "claude_docs, linear, 4 built-in")

        form.resetClaudeTools()
        form.claudeSelection?.switchBuiltin("Skill", chosen: false)
        #expect(form.claudeBlocksDismissal)
        form.discardClaudeTools()
        #expect(!form.claudeBlocksDismissal)
        #expect(form.claudeToolsSummary == "Default: claude_docs, 4 built-in")
        #expect(form.claudeSelection?.toolsToSend == nil)
    }

    /// 0.9.27 lists tools for an existing agent only, and asks for its id.
    @Test(arguments: [
        (404, "unimplemented", "unknown method"),
        (400, "invalid_argument", "child_id is required"),
    ])
    func anOlderServerSaysTheRowNeedsANewerServer(
        status: Int, code: String, message: String
    ) async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let plain = lists(models: [model("anthropic/claude")], executors: [executor("e1")])
        let server = try await StubServer { request in
            switch request.method {
            case "ListClaudeTools": return try .error(status, code: code, message: message)
            default: return try plain(request)
            }
        }
        let form = try await open(server, fixture: fixture)
        form.kind = "claude"
        #expect(await waitUntil { form.claudeNeedsNewerServer })
        #expect(form.claudeToolsSummary == "Needs a newer server")
        #expect(form.claudeChoice == nil)
    }

    @Test func noDirectoryStillShowsTheChoiceAndTheChecklistAsksForIt() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer { ask in
            try .unary(ask.choiceOnly ? claudeAnswer() : claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.kind = "claude"
        #expect(await waitUntil { form.claudeChoice != nil })
        #expect(form.claudeToolsSummary == "Default: claude_docs, 4 built-in")
        #expect(form.claudeListingTarget == nil)
        #expect(form.claudeListingProblem == "Enter the working directory first.")
        let choice = try #require(try listRequests(server).first { $0.choiceOnly })
        #expect(choice.hasSpawn && choice.spawn.cwd == "" && choice.spawn.kind == "claude")

        form.cwd = "/work"
        #expect(form.claudeListingProblem == nil)
        if case .planned(let planned)? = form.claudeListingTarget {
            #expect(planned.cwd == "/work" && planned.kind == "claude")
        } else {
            Issue.record("expected a planned listing")
        }
    }

    @Test func theListingAsksThePlannedSpawnTheSpawnSends() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer(
            presets: [preset("seat", kind: "claude")],
            executors: [executor("e1"), executor("e2")]
        ) { ask in
            try .unary(ask.choiceOnly ? claudeAnswer() : claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.preset = "seat"
        form.cwd = "/work"
        form.executorID = "e2"
        form.model = "anthropic/claude"
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchBuiltins(false)
        #expect(await form.confirmClaudeTools())
        await form.submit()
        let full = try #require(try listRequests(server).first { !$0.choiceOnly })
        let spawn = try #require(try spawnRequests(server).last)
        #expect(full.spawn.preset == "seat" && spawn.preset == "seat")
        #expect(full.spawn.cwd == "/work" && spawn.cwd == "/work")
        #expect(full.spawn.executors == ["e2"] && spawn.executors == ["e2"])
        #expect(full.spawn.model == "anthropic/claude" && spawn.model == "anthropic/claude")
        #expect(full.spawn.kind == spawn.kind)
        #expect(!full.spawn.hasClaudeTools)
        #expect(spawn.hasClaudeTools && spawn.claudeTools.items.isEmpty)
    }

    @Test func anotherAgentFromTheFormStartsWithNoKeptChoice() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer { ask in
            try .unary(ask.choiceOnly ? claudeAnswer() : claudeAnswer(full: true))
        }
        let id = UUID()
        let first = try await open(server, fixture: fixture, id: id)
        first.kind = "claude"
        first.cwd = "/work"
        #expect(await waitUntil { first.claudeChoice != nil })
        first.adoptClaudeListing(try await loadListing(first))
        first.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(await first.confirmClaudeTools())
        await first.submit()
        let firstSpawn = try #require(try spawnRequests(server).last)
        #expect(firstSpawn.hasClaudeMcpServers)

        let second = try await open(server, fixture: fixture, id: id)
        #expect(second.kind == "claude" && second.showsClaudeToolsRow)
        #expect(await waitUntil { second.claudeChoice != nil })
        #expect(second.claudeToolsSummary == "Default: claude_docs, 4 built-in")
        await second.submit()
        let secondSpawn = try #require(try spawnRequests(server).last)
        #expect(!secondSpawn.hasClaudeMcpServers && !secondSpawn.hasClaudeTools)
    }

    @Test func theRowReadsDefaultUntilTheAnswerForTheCurrentValuesLands() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let gate = DispatchSemaphore(value: 0)
        let calls = Mutex(0)
        let server = try await GatedServer { request in
            switch request.method {
            case "ListPresets": return try .unary(Rafiki_V1_ListPresetsResponse())
            case "ListModels": return try .unary(Rafiki_V1_ListModelsResponse())
            case "ListExecutors": return try .unary(Rafiki_V1_ListExecutorsResponse())
            case "ListClaudeTools":
                let n = calls.withLock { value in
                    defer { value += 1 }
                    return value
                }
                if n == 0 {
                    return try .unary(claudeAnswer(servers: ["old"], source: "preset"))
                }
                if n == 1 {
                    gate.wait()
                    return try .unary(claudeAnswer(servers: ["new"]))
                }
                return try .error(500, code: "internal")
            default: return .proxyError(500)
            }
        }
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: fixture.defaults, server: UUID())
        await form.load()
        form.kind = "claude"
        #expect(await waitUntil { form.claudeToolsSummary == "Preset: old, 4 built-in" })
        form.cwd = "/new"
        #expect(form.claudeChoice == nil && form.claudeToolsSummary == "Default")
        #expect(form.claudeResetTitle == "Use default")
        #expect(await waitUntil { calls.withLock { $0 } >= 2 })
        #expect(form.claudeChoice == nil && form.claudeToolsSummary == "Default")
        gate.signal()
        #expect(await waitUntil { form.claudeToolsSummary == "Default: new, 4 built-in" })
        form.cwd = "/fail"
        #expect(await waitUntil { calls.withLock { $0 } >= 3 })
        try await Task.sleep(for: .milliseconds(100))
        #expect(form.claudeChoice == nil && form.claudeToolsSummary == "Default")
    }

    @Test func aKeptChoiceSurvivesValueChangesAndLeavingClaude() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer(
            presets: [preset("seat", kind: "claude")],
            executors: [executor("e1"), executor("e2")]
        ) { ask in
            if ask.choiceOnly {
                if ask.spawn.preset == "seat" {
                    return try .unary(claudeAnswer(servers: ["linear"], source: "preset"))
                }
                return try .unary(claudeAnswer())
            }
            return try .unary(claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.kind = "claude"
        form.cwd = "/work"
        #expect(await waitUntil { form.claudeChoice?.servers == ["claude_docs"] })
        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(await form.confirmClaudeTools())
        #expect(form.claudeToolsSummary == "claude_docs, linear, 4 built-in")

        form.cwd = "/other"
        #expect(await waitUntil { form.claudeChoice != nil })
        #expect(form.claudeToolsSummary == "claude_docs, linear, 4 built-in")

        form.executorID = "e2"
        #expect(await waitUntil { form.claudeChoice != nil })
        #expect(form.claudeToolsSummary == "claude_docs, linear, 4 built-in")

        form.preset = "seat"
        #expect(await waitUntil { form.claudeChoice?.source == "preset" })
        #expect(form.claudeToolsSummary == "claude_docs, linear, 4 built-in")
        #expect(form.claudeResetTitle == "Use preset")

        form.preset = nil
        #expect(await waitUntil { form.claudeChoice?.source == "default" })
        #expect(form.claudeToolsSummary == "claude_docs, linear, 4 built-in")
        form.kind = "fundi"
        #expect(!form.showsClaudeToolsRow && form.claudeToolsSummary.isEmpty)
        #expect(form.claudeListingTarget == nil)
        form.kind = "claude"
        #expect(form.showsClaudeToolsRow)
        #expect(await waitUntil { form.claudeChoice?.source == "default" })
        #expect(form.claudeToolsSummary == "claude_docs, linear, 4 built-in")
        if case .planned(let planned)? = form.claudeListingTarget {
            #expect(planned.hasClaudeMcpServers)
            #expect(planned.claudeMcpServers.items == ["claude_docs", "linear"])
            #expect(!planned.hasClaudeTools)
        } else {
            Issue.record("expected a planned listing")
        }
        form.model = "anthropic/claude"
        await form.submit()
        let spawn = try #require(try spawnRequests(server).last)
        #expect(spawn.hasClaudeMcpServers)
        #expect(spawn.claudeMcpServers.items == ["claude_docs", "linear"])
        #expect(!spawn.hasClaudeTools)
    }

    @Test func aKeptChoiceThatEqualsThePresetLosesItsPrefix() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer(presets: [preset("mine", kind: "claude")]) { ask in
            if ask.choiceOnly {
                if ask.spawn.preset == "mine" {
                    return try .unary(
                        claudeAnswer(servers: ["claude_docs", "linear"], source: "preset"))
                }
                return try .unary(claudeAnswer())
            }
            return try .unary(claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.kind = "claude"
        form.cwd = "/work"
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(await form.confirmClaudeTools())
        #expect(form.claudeToolsSummary == "claude_docs, linear, 4 built-in")
        let row = Rafiki_V1_PresetRow.with {
            $0.name = "mine"
            $0.kind = "claude"
            $0.claudeMcpServers.items = ["claude_docs", "linear"]
            $0.claudeTools.items = defaultClaudeTools
        }
        form.adoptPreset(row)
        #expect(await waitUntil { form.claudeChoice?.source == "preset" })
        #expect(form.claudeToolsSummary == "Preset: claude_docs, linear, 4 built-in")
        if case .planned(let planned)? = form.claudeListingTarget {
            #expect(!planned.hasClaudeMcpServers && !planned.hasClaudeTools)
        } else {
            Issue.record("expected a planned listing")
        }
        form.model = "anthropic/claude"
        await form.submit()
        let spawn = try #require(try spawnRequests(server).last)
        #expect(!spawn.hasClaudeMcpServers && !spawn.hasClaudeTools)
    }

    @Test func discardAfterAValueChangeUsesTheSelectionsListing() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer { ask in
            try .unary(ask.choiceOnly ? claudeAnswer() : claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.kind = "claude"
        form.cwd = "/work"
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(await form.confirmClaudeTools())
        form.cwd = "/other"
        #expect(await waitUntil { form.claudeChoice != nil })
        form.claudeSelection?.switchBuiltin("Skill", chosen: false)
        #expect(form.claudeBlocksDismissal)
        form.discardClaudeTools()
        #expect(!form.claudeBlocksDismissal)
        #expect(form.claudeSelection?.serversToSend == ["claude_docs", "linear"])
        #expect(form.claudeSelection?.toolsToSend == nil)
        #expect(form.claudeToolsSummary == "claude_docs, linear, 4 built-in")
        form.resetClaudeTools()
        #expect(form.claudeToolsSummary == "Default: claude_docs, 4 built-in")
        #expect(form.claudeSelection?.serversToSend == nil)
        #expect(form.claudeSelection?.toolsToSend == nil)
    }

    @Test func aChangedListThatEqualsTheDefaultIsNotSent() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer { ask in
            try .unary(ask.choiceOnly ? claudeAnswer() : claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.kind = "claude"
        form.cwd = "/work"
        form.model = "m"
        #expect(await waitUntil { form.claudeChoice != nil })
        let listing = try await loadListing(form)
        form.adoptClaudeListing(listing)
        form.claudeSelection?.switchBuiltin("TaskStop", chosen: false)
        #expect(await form.confirmClaudeTools())
        #expect(form.claudeToolsSummary == "claude_docs, 3 built-in")
        form.adoptClaudeListing(listing)
        form.claudeSelection?.switchBuiltin("TaskStop", chosen: true)
        #expect(await form.confirmClaudeTools())
        #expect(form.claudeToolsSummary == "Default: claude_docs, 4 built-in")
        await form.submit()
        let spawn = try #require(try spawnRequests(server).last)
        #expect(!spawn.hasClaudeMcpServers && !spawn.hasClaudeTools)
    }

    @Test func savingTheFormAsAPresetKeepsBothClaudeLists() async throws {
        let fixture = TestDefaults()
        defer { fixture.remove() }
        let server = try await claudeServer { ask in
            try .unary(ask.choiceOnly ? claudeAnswer() : claudeAnswer(full: true))
        }
        let form = try await open(server, fixture: fixture)
        form.kind = "claude"
        form.cwd = "/work"
        form.model = "m"
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        form.claudeSelection?.switchBuiltin("TaskStop", chosen: false)
        #expect(await form.confirmClaudeTools())
        #expect(form.claudeToolsSummary == "claude_docs, linear, 3 built-in")
        form.startPreset()
        let editor = try #require(form.newPreset)
        #expect(editor.row.kind == "claude")
        #expect(editor.row.claudeMcpServers.items == ["claude_docs", "linear"])
        #expect(editor.row.claudeTools.items == ["Skill", "WebSearch", "WebFetch"])
    }
}
