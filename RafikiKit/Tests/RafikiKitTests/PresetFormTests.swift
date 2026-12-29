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
            defaults: UserDefaults(suiteName: "preset.\(UUID())")!)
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

    @Test func typedNamesAreSplitAndNotRepeated() {
        var list = PresetList(nil)
        list.add("a, b  a\nc")
        #expect(list.names == ["a", "b", "c"])
        #expect(list.list == nil)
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
