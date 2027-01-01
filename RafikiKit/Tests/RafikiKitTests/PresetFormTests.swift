import Foundation
import RafikiSDK
import Synchronization
import Testing

@testable import RafikiKit

private func full() -> Rafiki_V1_PresetRow {
    .with {
        $0.version = 7
        $0.name = "work"
        $0.description_p = "daily"
        $0.kind = "fundi"
        $0.provider = "openrouter"
        $0.model = "m1"
        $0.thinking = "high"
        $0.executor = "os=linux"
        $0.labels = ["team": "a", "area": "b"]
        $0.tools = .init()
        $0.skills.items = ["rafiki:brainstorming"]
        $0.contextFiles = false
        $0.systemPrompt = "sys"
        $0.appendSystemPrompt = "more"
        $0.maxCost = 1.234567
        $0.maxDepth = 0
        $0.maxChildren = 3
        $0.secrets.items = ["aws-*"]
        $0.pins = [
            .with {
                $0.text = "rule"
                $0.why = "because"
            },
            .with {
                $0.memoryPath = "a.b.c"
                $0.why = "too"
            },
        ]
        $0.providerKeys.keys = ["openrouter": "acme"]
    }
}

/// A daemon that holds one preset and records what is put.
private final class Daemon: Sendable {
    let current: Mutex<Rafiki_V1_PresetRow?>
    let puts = Mutex<[Rafiki_V1_PresetRow]>([])

    init(_ row: Rafiki_V1_PresetRow?) { current = Mutex(row) }

    func serve() async throws -> StubServer {
        try await StubServer { [self] request in
            switch request.method {
            case "GetPreset":
                let name = try request.message(Rafiki_V1_GetPresetRequest.self).name
                guard let row = current.withLock({ $0 }), row.name == name else {
                    return try .error(404, code: "not_found")
                }
                return try .unary(Rafiki_V1_GetPresetResponse.with { $0.rows = [row] })
            case "PutPreset":
                let row = try request.message(Rafiki_V1_PutPresetRequest.self).preset
                puts.withLock { $0.append(row) }
                return try .unary(Rafiki_V1_PutPresetResponse.with { $0.preset = row })
            case "ListModels":
                let kind = try request.message(Rafiki_V1_ListModelsRequest.self).kind
                return try .unary(
                    Rafiki_V1_ListModelsResponse.with {
                        $0.models = [.with { $0.id = kind == "claude" ? "c1" : "m1" }]
                    })
            default: return .proxyError(500)
            }
        }
    }
}

@MainActor
@Suite struct PresetFormTests {
    private func form(
        _ row: Rafiki_V1_PresetRow, isNew: Bool = false, on server: StubServer
    ) throws -> PresetForm {
        PresetForm(
            row, isNew: isNew, known: [], client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: UserDefaults(suiteName: "preset.\(UUID())")!, server: UUID())
    }

    @Test func theToolsOfTheServerReplaceTheExamples() async throws {
        let row = Rafiki_V1_PresetRow.with {
            $0.name = "work"
            $0.kind = "fundi"
            $0.tools.items = ["read"]
        }
        let old = try form(row, on: try await Daemon(nil).serve())
        await old.load()
        #expect(old.toolNames == ["read"] && !old.knowsEveryTool)

        let server = try await StubServer { request in
            guard request.method == "ListBuiltinTools" else { return .proxyError(500) }
            return try .unary(
                Rafiki_V1_ListBuiltinToolsResponse.with {
                    $0.tools = ["bash", "read"].map { name in
                        .with {
                            $0.name = name
                            $0.summary = "Does \(name)."
                        }
                    }
                })
        }
        let new = try form(row, on: server)
        await new.load()
        #expect(new.toolNames == ["bash", "read"] && new.knowsEveryTool)
        #expect(new.toolSummaries["bash"] == "Does bash." && !new.hasChanges)
    }

    @Test func anUntouchedPresetGoesBackAsItCame() async throws {
        let server = try await Daemon(nil).serve()
        #expect(try form(full(), on: server).row == full())
        #expect(try !form(full(), on: server).hasChanges)
        let claude = Rafiki_V1_PresetRow.with {
            $0.name = "c"
            $0.kind = "claude"
            $0.workspaceTools = "native"
            $0.mcpServers = .init()
            $0.providerKeys = .init()
        }
        #expect(try form(claude, on: server).row == claude)
    }

    @Test func aSaveKeepsTheFieldsThatDidNotChange() async throws {
        let daemon = Daemon(full())
        let server = try await daemon.serve()
        let form = try form(full(), on: server)
        form.draft.description_p = "nightly"
        form.tools.mode = .unset
        form.skills.mode = .none
        form.budget = ""
        #expect(form.hasChanges)
        await form.save()
        #expect(form.saved != nil)
        var expected = full()
        expected.description_p = "nightly"
        expected.clearTools()
        expected.skills = .init()
        expected.clearMaxCost()
        #expect(daemon.puts.withLock { $0 } == [expected])
    }

    @Test func aPresetChangedElsewhereIsNotOverwritten() async throws {
        var newer = full()
        newer.version = 8
        for current in [newer, nil] {
            let daemon = Daemon(current)
            let server = try await daemon.serve()
            let form = try form(full(), on: server)
            form.draft.description_p = "mine"
            await form.save()
            #expect(form.saved == nil)
            #expect(form.error != nil)
            #expect(daemon.puts.withLock { $0 }.isEmpty)
        }
    }

    @Test func aNewPresetDoesNotReplaceOneWithItsName() async throws {
        let daemon = Daemon(full())
        let server = try await daemon.serve()
        let form = try form(full(), isNew: true, on: server)
        await form.save()
        #expect(form.error == "There is already a preset named work.")
        form.draft.name = "other"
        await form.save()
        #expect(form.saved?.name == "other")
        #expect(daemon.puts.withLock { $0 }.count == 1)
    }

    @Test func anotherKindDropsWhatItDoesNotTake() async throws {
        let server = try await Daemon(nil).serve()
        let form = try form(full(), on: server)
        await form.setKind("claude")
        #expect(form.model.isEmpty)
        #expect(form.row.provider.isEmpty)
        #expect(form.row.thinking.isEmpty)
        #expect(form.row.systemPrompt.isEmpty)
        #expect(!form.row.hasTools && !form.row.hasSkills && !form.row.hasContextFiles)
        #expect(form.row.appendSystemPrompt == "more")
        #expect(form.row.hasSecrets)
        await form.setKind("fundi")
        #expect(form.row.systemPrompt == "sys")
        #expect(form.row.hasTools)
    }

    @Test func editingAPresetKeepsItsClaudeLists() async throws {
        let server = try await Daemon(nil).serve()
        let row = Rafiki_V1_PresetRow.with {
            $0.name = "c"
            $0.kind = "claude"
            $0.claudeMcpServers.items = ["claude_docs"]
            $0.claudeTools.items = ["Skill"]
        }
        #expect(try form(row, on: server).row == row)
        let daemon = Daemon(row)
        let live = try await daemon.serve()
        let edited = try form(row, on: live)
        edited.draft.description_p = "nightly"
        await edited.save()
        let put = try #require(daemon.puts.withLock { $0.first })
        #expect(put.description_p == "nightly")
        #expect(put.hasClaudeMcpServers && put.claudeMcpServers.items == ["claude_docs"])
        #expect(put.hasClaudeTools && put.claudeTools.items == ["Skill"])

        let none = Rafiki_V1_PresetRow.with {
            $0.name = "c"
            $0.kind = "claude"
            $0.claudeMcpServers.items = []
        }
        #expect(try form(none, on: server).row == none)

        let other = try form(row, on: server)
        await other.setKind("fundi")
        #expect(!other.row.hasClaudeMcpServers && !other.row.hasClaudeTools)
    }

    @Test func aNewModelDropsTheOldProvider() async throws {
        let server = try await Daemon(nil).serve()
        let form = try form(full(), on: server)
        form.model = "m1"
        #expect(form.row.provider == "openrouter")
        form.model = "m2"
        #expect(form.row.provider.isEmpty)
    }

    @Test func badFieldsAreRefused() async throws {
        let server = try await Daemon(nil).serve()
        let changes: [(PresetForm) -> Void] = [
            { $0.draft.name = "" }, { $0.draft.name = "a b" }, { $0.draft.name = "a:b:c" },
            { $0.draft.name = "é" }, { $0.draft.name = "a:" }, { $0.budget = "-1" },
            { $0.budget = "x" }, { $0.maxDepth = "1.5" }, { $0.maxChildren = "-1" },
            {
                $0.tools.mode = .only
                $0.tools.names = []
            },
            { $0.addLabel() }, { $0.addPin() }, { $0.labels[0].key = $0.labels[1].key },
        ]
        for (index, change) in changes.enumerated() {
            let form = try form(full(), on: server)
            #expect(form.problem == nil)
            change(form)
            #expect(form.problem != nil, "change \(index)")
        }
        let zero = try form(full(), on: server)
        zero.budget = "0"
        #expect(zero.problem == nil)
        #expect(zero.row.hasMaxCost && zero.row.maxCost == 0)
    }

    @Test func providerKeysGoBackToNotSet() async throws {
        let server = try await Daemon(nil).serve()
        let form = try form(full(), on: server)
        form.setKey("", for: "openrouter")
        #expect(!form.row.hasProviderKeys)
        form.setKey("home", for: "openai")
        #expect(form.row.providerKeys.keys == ["openai": "home"])
    }

    @Test func seatsAreApartFromTheOperatorsOwn() {
        let rows = ["b", "z:two", "a", "m:x", "z:one"].map { name in
            Rafiki_V1_PresetRow.with { $0.name = name }
        }
        let (own, groups) = PresetNames.split(rows)
        #expect(own.map(\.name) == ["a", "b"])
        #expect(groups.map(\.name) == ["m", "z"])
        #expect(groups.last?.rows.map(\.name) == ["z:one", "z:two"])
    }

}

@MainActor
@Suite struct SpawnPresetTests {
    private let defaults = UserDefaults(suiteName: "spawnpreset.\(UUID())")!
    private let id = UUID()

    private func server(
        presets: [Rafiki_V1_PresetRow], executors: [String] = ["e1", "e2"]
    ) async throws -> StubServer {
        try await StubServer { request in
            switch request.method {
            case "ListPresets": return try .unary(Rafiki_V1_ListPresetsResponse.with { $0.rows = presets })
            case "ListModels":
                let kind = try request.message(Rafiki_V1_ListModelsRequest.self).kind
                return try .unary(
                    Rafiki_V1_ListModelsResponse.with { $0.models = [.with { $0.id = "\(kind)-model" }] })
            case "ListExecutors":
                return try .unary(
                    Rafiki_V1_ListExecutorsResponse.with {
                        $0.rows = executors.map { id in
                            .with {
                                $0.id = id
                                $0.machine = id
                                $0.connected = true
                                $0.eligible = true
                            }
                        }
                    })
            case "Spawn": return try .unary(Rafiki_V1_SpawnResponse.with { $0.childID = "c1" })
            default: return .proxyError(500)
            }
        }
    }

    private func open(_ server: StubServer) async throws -> SpawnForm {
        let form = SpawnForm(
            client: try RafikiClient(baseURL: server.url, token: "t"), defaults: defaults, server: id)
        await form.load()
        return form
    }

    private func preset(_ name: String, kind: String = "fundi") -> Rafiki_V1_PresetRow {
        .with {
            $0.name = name
            $0.kind = kind
            $0.model = "pinned"
            $0.maxCost = 5
        }
    }

    private func spawn(_ form: SpawnForm, preset: String?, cwd: String, executor: String?) async {
        form.preset = preset
        form.cwd = cwd
        form.model = "m"
        form.executorID = executor
        await form.submit()
        #expect(form.spawned != nil)
    }

    @Test func aNewFormStartsWhereTheLastAgentWasMade() async throws {
        let server = try await server(presets: [preset("a"), preset("b", kind: "claude")])
        await spawn(try await open(server), preset: "a", cwd: "/a", executor: "e1")
        await spawn(try await open(server), preset: "b", cwd: "/b", executor: "e2")
        let form = try await open(server)
        #expect(form.preset == "b")
        #expect(form.effectiveKind == "claude")
        #expect(form.cwd == "/b" && form.executorID == "e2")
        #expect(form.problem == nil)
        #expect(form.emptyBudgetTitle == "From preset: 5")
        form.preset = "a"
        #expect(form.cwd == "/a" && form.executorID == "e1")
        form.cwd = "/typed"
        form.preset = "b"
        #expect(form.cwd == "/typed" && form.executorID == "e1")
    }

    @Test func aRememberedExecutorThatIsGoneMustBeChosenAgain() async throws {
        let first = try await server(presets: [])
        await spawn(try await open(first), preset: nil, cwd: "/a", executor: "e1")
        let second = try await server(presets: [], executors: ["e2"])
        let form = try await open(second)
        form.model = "m"
        #expect(form.missingExecutorID == "e1")
        #expect(form.problem != nil)
        form.executorID = nil
        #expect(form.problem == nil)
    }

    @Test func aDeletedPresetIsNotUsed() async throws {
        let first = try await server(presets: [preset("a")])
        await spawn(try await open(first), preset: "a", cwd: "/a", executor: nil)
        let second = try await server(presets: [])
        let form = try await open(second)
        #expect(form.preset == nil)
        #expect(form.loadError == "The preset a is gone.")
    }

    @Test func choicesBecomeAPreset() async throws {
        let server = try await server(presets: [preset("a")])
        let form = try await open(server)
        form.preset = "a"
        form.cwd = "/work"
        #expect(!form.canSavePreset)
        form.model = "fundi-model"
        form.budget = "9"
        #expect(form.canSavePreset)
        form.startPreset()
        let editor = try #require(form.newPreset)
        #expect(editor.isNew && editor.draft.name.isEmpty)
        editor.draft.name = "mine"
        #expect(editor.row.model == "fundi-model" && editor.row.maxCost == 9)
        form.adoptPreset(editor.row)
        #expect(form.preset == "mine" && form.newPreset == nil)
        #expect(form.model.isEmpty && form.budget.isEmpty && form.cwd == "/work")
        #expect(!form.canSavePreset)
    }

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

    @Test func savingTheFormAsAPresetCarriesAChangedClaudeChoice() async throws {
        let seat = preset("a", kind: "claude")
        let server = try await StubServer { request in
            switch request.method {
            case "ListPresets":
                return try .unary(Rafiki_V1_ListPresetsResponse.with { $0.rows = [seat] })
            case "ListModels":
                return try .unary(Rafiki_V1_ListModelsResponse())
            case "ListExecutors":
                return try .unary(Rafiki_V1_ListExecutorsResponse())
            case "ListClaudeTools":
                let ask = try request.message(Rafiki_V1_ListClaudeToolsRequest.self)
                return try .unary(
                    Rafiki_V1_ListClaudeToolsResponse.with {
                        if !ask.choiceOnly {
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
                                        }
                                    ]
                                },
                            ]
                            $0.builtins = [
                                .with {
                                    $0.name = "Skill"
                                    $0.bytes = 400
                                }
                            ]
                        }
                        $0.chosenMcpServers.items = ["claude_docs"]
                        $0.chosenTools.items = ["Skill"]
                        $0.choiceSource = "default"
                    })
            default: return .proxyError(500)
            }
        }
        let form = try await open(server)
        form.preset = "a"
        form.cwd = "/work"
        #expect(form.showsClaudeToolsRow)
        #expect(await waitUntil { form.claudeChoice != nil })
        let listing = ClaudeToolListing(
            servers: [
                .init(
                    name: "claude_docs", shortName: "claude_docs", status: "connected",
                    tools: [.init(name: "search", bytes: 400)]),
                .init(
                    name: "claude_ai_Linear", shortName: "linear", status: "connected",
                    tools: [.init(name: "list", bytes: 400)]),
            ],
            builtins: [.init(name: "Skill", bytes: 400)],
            chosenServers: ["claude_docs"], chosenTools: ["Skill"], choiceSource: "default")
        form.adoptClaudeListing(listing)
        #expect(!form.canSavePreset)
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(await form.confirmClaudeTools())
        #expect(form.canSavePreset)
        form.startPreset()
        let editor = try #require(form.newPreset)
        #expect(editor.row.kind == "claude")
        #expect(editor.row.hasClaudeMcpServers)
        #expect(editor.row.claudeMcpServers.items == ["claude_docs", "linear"])
        #expect(!editor.row.hasClaudeTools)
    }
}

private let presetClaudeBuiltins = ["Skill", "WebSearch", "WebFetch", "TaskStop"]

/// A claude preset with the two lists the test names, nil for an unset list.
private func claudeRow(servers: [String]? = nil, tools: [String]? = nil) -> Rafiki_V1_PresetRow {
    .with {
        $0.name = "c"
        $0.kind = "claude"
        if let servers { $0.claudeMcpServers.items = servers }
        if let tools { $0.claudeTools.items = tools }
    }
}

private func presetClaudeAnswer(
    servers: [String]? = ["claude_docs"], tools: [String]? = presetClaudeBuiltins,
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
            $0.builtins = presetClaudeBuiltins.map { name in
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

/// A daemon that holds one preset, records what is put and answers the tool listing.
private final class ClaudePresetDaemon: Sendable {
    let current: Mutex<Rafiki_V1_PresetRow?>
    let puts = Mutex<[Rafiki_V1_PresetRow]>([])
    let asks = Mutex<[Rafiki_V1_ListClaudeToolsRequest]>([])
    private let answer: @Sendable (Rafiki_V1_ListClaudeToolsRequest) throws -> StubServer.Answer

    init(
        _ row: Rafiki_V1_PresetRow?,
        answer: @escaping @Sendable (Rafiki_V1_ListClaudeToolsRequest) throws -> StubServer.Answer
    ) {
        current = Mutex(row)
        self.answer = answer
    }

    func serve() async throws -> StubServer {
        try await StubServer { [self] request in
            switch request.method {
            case "GetPreset":
                let name = try request.message(Rafiki_V1_GetPresetRequest.self).name
                guard let row = current.withLock({ $0 }), row.name == name else {
                    return try .error(404, code: "not_found")
                }
                return try .unary(Rafiki_V1_GetPresetResponse.with { $0.rows = [row] })
            case "PutPreset":
                let row = try request.message(Rafiki_V1_PutPresetRequest.self).preset
                puts.withLock { $0.append(row) }
                return try .unary(Rafiki_V1_PutPresetResponse.with { $0.preset = row })
            case "ListModels":
                return try .unary(
                    Rafiki_V1_ListModelsResponse.with { $0.models = [.with { $0.id = "anthropic/claude" }] })
            case "ListClaudeTools":
                let ask = try request.message(Rafiki_V1_ListClaudeToolsRequest.self)
                asks.withLock { $0.append(ask) }
                return try answer(ask)
            default: return .proxyError(500)
            }
        }
    }
}

@MainActor
@Suite struct PresetClaudeToolsTests {
    private func form(_ row: Rafiki_V1_PresetRow, on server: StubServer) throws -> PresetForm {
        PresetForm(
            row, isNew: false, known: [], client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: UserDefaults(suiteName: "preset.\(UUID())")!, server: UUID())
    }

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

    private func open(
        _ row: Rafiki_V1_PresetRow, url: URL, cwd: String = "/work",
        defaults: UserDefaults? = nil, serverID: UUID = UUID()
    ) async throws -> PresetForm {
        let form = PresetForm(
            row, isNew: false, known: [], client: try RafikiClient(baseURL: url, token: "t"),
            defaults: defaults ?? UserDefaults(suiteName: "preset.\(UUID())")!, server: serverID)
        form.cwd = cwd
        await form.load()
        return form
    }

    private enum StubListError: Error { case noListing }

    private func loadListing(_ form: PresetForm) async throws -> ClaudeToolListing {
        let target = try #require(form.claudeListingTarget)
        let store = ClaudeToolStore(client: form.client)
        store.load(target: target)
        #expect(
            await waitUntil {
                if case .loaded = store.state { return true } else { return false }
            })
        guard case .loaded(let listing) = store.state else { throw StubListError.noListing }
        return listing
    }

    private func defaultServer(
        _ row: Rafiki_V1_PresetRow?,
        answer: @escaping @Sendable (Rafiki_V1_ListClaudeToolsRequest) throws -> StubServer.Answer = {
            ask in try .unary(ask.choiceOnly ? presetClaudeAnswer() : presetClaudeAnswer(full: true))
        }
    ) async throws -> (ClaudePresetDaemon, StubServer) {
        let daemon = ClaudePresetDaemon(row, answer: answer)
        return (daemon, try await daemon.serve())
    }

    @Test func theRowShowsThePresetsTwoLists() async throws {
        let server = try await Daemon(nil).serve()
        #expect(try form(claudeRow(), on: server).claudeToolsSummary == "Default")
        #expect(
            try form(claudeRow(servers: [], tools: []), on: server).claudeToolsSummary
                == "no Claude servers, no built-in tools")
        #expect(
            try form(claudeRow(servers: [], tools: nil), on: server).claudeToolsSummary
                == "no Claude servers, default built-in")
        #expect(
            try form(
                claudeRow(servers: ["claude_docs", "linear/a", "linear/b", "linear/c", "linear/d"]),
                on: server
            ).claudeToolsSummary == "claude_docs, linear (4 tools), default built-in")
        #expect(
            try form(
                claudeRow(tools: ["Skill", "WebSearch", "WebFetch", "TaskStop", "Bash", "Read"]),
                on: server
            ).claudeToolsSummary == "default servers, 6 built-in")
        #expect(
            try form(
                claudeRow(
                    servers: ["claude_docs", "linear/a", "linear/b", "linear/c", "linear/d"],
                    tools: ["Skill", "WebSearch", "WebFetch", "TaskStop", "Bash", "Read"]),
                on: server
            ).claudeToolsSummary == "claude_docs, linear (4 tools), 6 built-in")
        #expect(try form(full(), on: server).claudeToolsSummary.isEmpty)
    }

    @Test func theChecklistStartsFromThePresetThenTheDaemonsDefault() async throws {
        let row = claudeRow(servers: ["linear"])
        let (_, server) = try await defaultServer(row)
        let form = try await open(row, url: server.url)
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        let selection = try #require(form.claudeSelection)
        #expect(selection.servers.first { $0.name == "claude_ai_Linear" }?.state == .on)
        #expect(selection.servers.first { $0.name == "claude_docs" }?.state == .off)
        #expect(selection.builtinsState == .on)
        #expect(selection.serversToSend == nil && selection.toolsToSend == nil)

        let bare = claudeRow()
        let (_, other) = try await defaultServer(bare)
        let unset = try await open(bare, url: other.url)
        #expect(await waitUntil { unset.claudeChoice != nil })
        unset.adoptClaudeListing(try await loadListing(unset))
        let second = try #require(unset.claudeSelection)
        #expect(second.servers.first { $0.name == "claude_docs" }?.state == .on)
        #expect(second.servers.first { $0.name == "claude_ai_Linear" }?.state == .off)
        #expect(second.builtinsState == .on)
    }

    @Test func doneStoresOnlyTheListTheOperatorChanged() async throws {
        let row = claudeRow(servers: ["linear"])
        let (_, server) = try await defaultServer(row)
        let form = try await open(row, url: server.url)
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        #expect(await form.confirmClaudeTools())
        #expect(form.row.claudeMcpServers.items == ["linear"])
        #expect(!form.row.hasClaudeTools)
        #expect(!form.hasChanges)

        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchServer("claude_docs", chosen: true)
        #expect(await form.confirmClaudeTools())
        #expect(form.row.claudeMcpServers.items == ["claude_docs", "linear"])
        #expect(!form.row.hasClaudeTools)
        #expect(form.hasChanges)
    }

    @Test func aChangedListEqualToTheDefaultIsStored() async throws {
        let row = claudeRow(servers: ["claude_docs", "linear"])
        let (_, server) = try await defaultServer(row)
        let form = try await open(row, url: server.url)
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: false)
        #expect(await form.confirmClaudeTools())
        #expect(form.row.hasClaudeMcpServers)
        #expect(form.row.claudeMcpServers.items == ["claude_docs"])
        #expect(form.hasChanges)
    }

    @Test func anUnknownStoredNameSurvivesDoneWithAndWithoutAChange() async throws {
        let row = claudeRow(servers: ["claude_docs", "mystery"], tools: ["Skill"])
        let (_, server) = try await defaultServer(row)
        let form = try await open(row, url: server.url)
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        #expect(await form.confirmClaudeTools())
        #expect(form.row.claudeMcpServers.items == ["claude_docs", "mystery"])
        #expect(form.row.claudeTools.items == ["Skill"])
        #expect(!form.hasChanges)

        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchBuiltin("WebSearch", chosen: true)
        #expect(await form.confirmClaudeTools())
        #expect(form.row.claudeMcpServers.items == ["claude_docs", "mystery"])
        #expect(form.row.claudeTools.items == ["Skill", "WebSearch"])
    }

    @Test func useDefaultMakesBothListsUnset() async throws {
        let row = claudeRow(servers: ["linear"], tools: ["Skill"])
        let (_, server) = try await defaultServer(row)
        let form = try await open(row, url: server.url)
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        form.resetClaudeTools()
        #expect(!form.row.hasClaudeMcpServers)
        #expect(!form.row.hasClaudeTools)
        #expect(form.claudeToolsSummary == "Default")
        #expect(form.claudeSelection?.servers.first { $0.name == "claude_docs" }?.state == .on)
        #expect(form.claudeSelection?.builtinsState == .on)
    }

    @Test func anExplicitNoneIsStoredAsAPresentEmptyList() async throws {
        let row = claudeRow(servers: ["linear"], tools: ["Skill"])
        let (_, server) = try await defaultServer(row)
        let form = try await open(row, url: server.url)
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: false)
        #expect(await form.confirmClaudeTools())
        #expect(form.row.hasClaudeMcpServers)
        #expect(form.row.claudeMcpServers.items.isEmpty)
        #expect(form.claudeToolsSummary == "no Claude servers, 1 built-in")
    }

    @Test func thePlannedSpawnCarriesTheRuleTheDirectoryAndTheWorkspaceTools() async throws {
        var row = claudeRow(servers: ["linear"])
        row.executor = "os=linux"
        row.workspaceTools = "native"
        let (daemon, server) = try await defaultServer(row)
        let form = try await open(row, url: server.url)
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        let asks = daemon.asks.withLock { $0 }
        let choice = try #require(asks.first { $0.choiceOnly })
        #expect(choice.spawn.kind == "claude")
        #expect(choice.spawn.cwd == "/work")
        #expect(choice.spawn.executorSelector == "os=linux")
        #expect(choice.spawn.workspaceTools == "native")
        #expect(choice.spawn.preset.isEmpty)
        #expect(!choice.spawn.hasClaudeMcpServers && !choice.spawn.hasClaudeTools)
        let full = try #require(asks.first { !$0.choiceOnly })
        #expect(full.spawn.kind == "claude")
        #expect(full.spawn.cwd == "/work")
        #expect(full.spawn.executorSelector == "os=linux")
        #expect(full.spawn.workspaceTools == "native")
        #expect(full.spawn.preset.isEmpty)
        #expect(!full.spawn.hasClaudeMcpServers && !full.spawn.hasClaudeTools)

        form.draft.executor = "os=darwin"
        #expect(
            await waitUntil {
                daemon.asks.withLock { $0.contains { $0.spawn.executorSelector == "os=darwin" } }
            })
        form.draft.workspaceTools = "rafiki"
        #expect(
            await waitUntil {
                daemon.asks.withLock { $0.contains { $0.spawn.workspaceTools == "rafiki" } }
            })
    }

    @Test func anAnswerForOlderValuesIsIgnored() async throws {
        let gate = DispatchSemaphore(value: 0)
        let first = Mutex(true)
        let server = try await GatedServer { request in
            switch request.method {
            case "ListClaudeTools":
                let isFirst = first.withLock { value in
                    defer { value = false }
                    return value
                }
                if isFirst {
                    gate.wait()
                    return try .unary(presetClaudeAnswer(servers: ["old"]))
                }
                return try .unary(presetClaudeAnswer(servers: ["new"]))
            case "ListModels":
                return try .unary(Rafiki_V1_ListModelsResponse())
            default: return .proxyError(500)
            }
        }
        let form = try await open(claudeRow(), url: server.url)
        #expect(await waitUntil { first.withLock { !$0 } })
        form.draft.executor = "os=darwin"
        #expect(await waitUntil { form.claudeChoice?.servers == ["new"] })
        gate.signal()
        try await Task.sleep(for: .milliseconds(200))
        #expect(form.claudeChoice?.servers == ["new"])
    }

    @Test(arguments: [
        (404, "unimplemented", "unknown method"),
        (400, "invalid_argument", "child_id is required"),
    ])
    func anOlderServerSaysTheRowNeedsANewerServer(
        status: Int, code: String, message: String
    ) async throws {
        let row = claudeRow(servers: ["linear"], tools: ["Skill"])
        let daemon = ClaudePresetDaemon(row) { _ in
            try .error(status, code: code, message: message)
        }
        let server = try await daemon.serve()
        let form = try await open(row, url: server.url)
        #expect(await waitUntil { form.claudeNeedsNewerServer })
        #expect(form.claudeToolsSummary == "Needs a newer server")
        #expect(form.claudeChoice == nil)
        #expect(form.claudeListingTarget != nil)
        await form.save()
        let put = try #require(daemon.puts.withLock { $0.first })
        #expect(put.claudeMcpServers.items == ["linear"])
        #expect(put.claudeTools.items == ["Skill"])
    }

    @Test func theDirectoryStartsAtTheLastUsedOnTheServerAndIsNoChange() async throws {
        let id = UUID()
        let defaults = UserDefaults(suiteName: "preset.\(UUID())")!
        defaults.set(["/most/recent", "/older"], forKey: "recentDirectories.\(id.uuidString)")
        let server = try await Daemon(nil).serve()
        let form = PresetForm(
            claudeRow(), isNew: false, known: [],
            client: try RafikiClient(baseURL: server.url, token: "t"), defaults: defaults, server: id)
        #expect(form.cwd == "/most/recent")
        #expect(!form.hasChanges)
        form.cwd = "/elsewhere"
        #expect(!form.hasChanges)
        #expect(form.row == claudeRow())

        let other = PresetForm(
            claudeRow(), isNew: false, known: [],
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: UserDefaults(suiteName: "preset.\(UUID())")!, server: UUID())
        #expect(other.cwd.isEmpty)
    }

    @Test func duplicateKeepsBothLists() async throws {
        var copy = claudeRow(servers: ["linear"], tools: ["Skill"])
        copy.name = ""
        let (daemon, server) = try await defaultServer(nil)
        let form = PresetForm(
            copy, isNew: true, known: [],
            client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: UserDefaults(suiteName: "preset.\(UUID())")!, server: UUID())
        await form.load()
        #expect(form.row.claudeMcpServers.items == ["linear"])
        #expect(form.row.claudeTools.items == ["Skill"])
        form.draft.name = "copy"
        await form.save()
        let put = try #require(daemon.puts.withLock { $0.first })
        #expect(put.claudeMcpServers.items == ["linear"])
        #expect(put.claudeTools.items == ["Skill"])
    }

    @Test func aChecklistReopenedAfterAValueChangeStartsFromTheNewDefault() async throws {
        let row = claudeRow()
        let (_, server) = try await defaultServer(row) { ask in
            let servers = ask.spawn.executorSelector == "os=linux" ? ["linear"] : ["claude_docs"]
            return try .unary(
                presetClaudeAnswer(
                    servers: servers, tools: presetClaudeBuiltins, full: !ask.choiceOnly))
        }
        let form = try await open(row, url: server.url)
        #expect(await waitUntil { form.claudeChoice?.servers == ["claude_docs"] })
        form.adoptClaudeListing(try await loadListing(form))
        #expect(form.claudeSelection?.servers.first { $0.name == "claude_docs" }?.state == .on)
        #expect(form.claudeSelection?.servers.first { $0.name == "claude_ai_Linear" }?.state == .off)
        #expect(await form.confirmClaudeTools())
        #expect(!form.hasChanges)

        form.draft.executor = "os=linux"
        #expect(await waitUntil { form.claudeChoice?.servers == ["linear"] })
        #expect(form.claudeSelection?.servers.first { $0.name == "claude_ai_Linear" }?.state == .on)
        #expect(form.claudeSelection?.servers.first { $0.name == "claude_docs" }?.state == .off)
        #expect(form.claudeSelection?.builtinsState == .on)

        form.adoptClaudeListing(try await loadListing(form))
        #expect(form.claudeSelection?.servers.first { $0.name == "claude_ai_Linear" }?.state == .on)
        #expect(form.claudeSelection?.servers.first { $0.name == "claude_docs" }?.state == .off)
        form.claudeSelection?.switchServer("claude_docs", chosen: true)
        #expect(await form.confirmClaudeTools())
        #expect(form.row.claudeMcpServers.items == ["claude_docs", "linear"])
        #expect(!form.row.hasClaudeTools)
        #expect(form.hasChanges)
    }

    @Test func aStagedChangeSurvivesANewerAnswerAndListing() async throws {
        let row = claudeRow()
        let (_, server) = try await defaultServer(row)
        let form = try await open(row, url: server.url)
        #expect(await waitUntil { form.claudeChoice != nil })
        form.adoptClaudeListing(try await loadListing(form))
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(form.claudeSelection?.serversToSend == ["claude_docs", "linear"])

        form.draft.executor = "os=darwin"
        #expect(await waitUntil { form.claudeChoice != nil })
        #expect(form.claudeSelection?.servers.first { $0.name == "claude_ai_Linear" }?.state == .on)
        #expect(form.claudeSelection?.serversToSend == ["claude_docs", "linear"])

        form.adoptClaudeListing(try await loadListing(form))
        #expect(form.claudeSelection?.servers.first { $0.name == "claude_ai_Linear" }?.state == .on)
        #expect(form.claudeSelection?.serversToSend == ["claude_docs", "linear"])
        #expect(await form.confirmClaudeTools())
        #expect(form.row.claudeMcpServers.items == ["claude_docs", "linear"])
    }
}

@MainActor
@Suite struct PresetListChecklistTests {
    private func only(_ names: [String]) -> PresetList {
        var list = PresetList(nil)
        list.mode = .only
        list.names = names
        return list
    }

    @Test func anUnknownStoredNameSurvivesAndKeepsItsRow() {
        let checklist = NameChecklist(known: ["home", "work"], names: ["home", "gone"])
        #expect(checklist.rows.map(\.name) == ["home", "work", "gone"])
        let unknown = checklist.rows.first { $0.name == "gone" }
        #expect(unknown?.isKnown == false)
        #expect(unknown?.note == "not known here")
        #expect(checklist.rows.first { $0.name == "home" }?.note == nil)

        var names = only(["gone"])
        names.toggle("gone")
        #expect(names.names.isEmpty)
        #expect(checklist.rows.contains { $0.name == "gone" })
    }

    @Test func tickingKeepsTheOrderOfTheOthersAndAppends() {
        var names = only(["a", "b", "c"])
        names.toggle("b")
        #expect(names.names == ["a", "c"])
        names.toggle("b")
        #expect(names.names == ["a", "c", "b"])
        names.include("d")
        #expect(names.names == ["a", "c", "b", "d"])
        names.include("c")
        #expect(names.names == ["a", "c", "b", "d"])
    }

    @Test func namesThatArriveLateKeepTheRowsInPlace() {
        var checklist = NameChecklist(known: [], names: ["work", "gone"])
        #expect(checklist.rows.map(\.note) == ["not known here", "not known here"])
        checklist.learn(["home", "work"])
        #expect(checklist.rows.map(\.name) == ["work", "gone", "home"])
        #expect(checklist.rows.map(\.note) == [nil, "not known here", nil])
        checklist.learn(["home", "work"])
        #expect(checklist.rows.count == 3)
    }

    @Test func aPatternAndANameBesideExamplesHaveNoNote() {
        let secrets = NameChecklist(known: ["home"], names: ["aws-*", "all", "gone"])
        #expect(secrets.rows.map(\.note) == [nil, nil, nil, "not known here"])
        let tools = NameChecklist(known: ["bash"], names: ["write"], isComplete: false)
        #expect(tools.rows.map(\.note) == [nil, nil])
    }

    @Test func typedTextThatIsAKnownNameIsNotOfferedAgain() {
        let checklist = NameChecklist(known: ["home", "work"], names: ["aws-*"])
        #expect(checklist.offeredName("home") == nil)
        #expect(checklist.offeredName("aws-*") == nil)
        #expect(checklist.offeredName("new") == "new")
        #expect(checklist.offeredName("  new  ") == "new")
    }

    @Test func spacesOnlyOfferNothing() {
        let checklist = NameChecklist(known: ["home"], names: [])
        #expect(checklist.offeredName("") == nil)
        #expect(checklist.offeredName("   ") == nil)
        #expect(checklist.offeredName("\n\t ") == nil)
        #expect(checklist.matches("   ").count == 1)
    }

    @Test func addingANameAppendsItsRowAndStopsOfferingIt() {
        var checklist = NameChecklist(known: ["home", "work"], names: ["home"])
        let before = checklist.rows.map(\.name)
        #expect(before == ["home", "work"])
        #expect(checklist.offeredName("aws-*") == "aws-*")

        checklist.include("aws-*")
        #expect(checklist.rows.map(\.name) == before + ["aws-*"])
        #expect(checklist.rows.last?.isKnown == false)
        #expect(checklist.offeredName("aws-*") == nil)
        #expect(checklist.matches("").map(\.name) == before + ["aws-*"])

        checklist.include("aws-*")
        #expect(checklist.rows.map(\.name) == before + ["aws-*"])
    }

    @Test func tickingKeepsEveryRowInPlaceAlsoForANewlyAddedName() {
        var list = only(["home"])
        var checklist = NameChecklist(known: ["home", "work"], names: list.names)
        let before = checklist.rows.map(\.name)

        list.include("new")
        checklist.include("new")
        #expect(list.names == ["home", "new"])
        #expect(checklist.rows.map(\.name) == before + ["new"])

        list.toggle("new")
        #expect(list.names == ["home"])
        #expect(checklist.rows.map(\.name) == before + ["new"])

        list.toggle("home")
        #expect(list.names.isEmpty)
        #expect(checklist.rows.map(\.name) == before + ["new"])
    }

    @Test func theThreeSummaries() {
        var names = PresetList(nil)
        #expect(names.summary == "None yet")
        names.names = ["a"]
        #expect(names.summary == "a")
        names.names = ["a", "b"]
        #expect(names.summary == "a, b")
        names.names = ["a", "b", "c", "d", "e"]
        #expect(names.summary == "5 names")
    }
}
