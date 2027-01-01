import Foundation
import RafikiSDK
import Testing

@testable import RafikiKit

private func source(_ change: (inout Rafiki_V1_ChildSummary) -> Void = { _ in }) -> Rafiki_V1_ChildSummary {
    .with {
        $0.childID = "c_a"
        $0.name = "alpha"
        $0.kind = "claude"
        $0.model = "anthropic/claude-opus-5-6"
        $0.status = "idle"
        $0.cwd = "/work"
        $0.parentChildID = "c_p"
        $0.maxCost = 5
        $0.maxChildren = 3
        $0.notify = "result"
        $0.contextWarning = "0.6"
        $0.routing = "prefer=a"
        $0.executorSet.items = ["all"]
        $0.secretSet = ["gh"]
        $0.labels = [
            "team": "x", "owner": "me", "rafiki/executor": "e1", "rafiki/preset": "default:impl",
            "fundi/root": "c_p",
        ]
        change(&$0)
    }
}

/// Answers every call of a fork; `refuse` names one that fails.
private func server(
    _ summary: Rafiki_V1_ChildSummary = source(), tokens: Int64? = nil, refuse: String? = nil,
    warnings: [String] = []
) async throws -> StubServer {
    try await StubServer { request in
        if request.method == refuse { return try .error(400, code: "invalid_argument") }
        switch request.method {
        case "GetChild":
            return try .unary(Rafiki_V1_GetChildResponse.with { $0.child = summary })
        case "ListModels":
            return try .unary(
                Rafiki_V1_ListModelsResponse.with {
                    $0.models = [
                        .with {
                            $0.id = "openrouter/z/glm"
                            $0.name = "GLM"
                            $0.contextWindow = 200_000
                        }
                    ]
                })
        case "StreamEvents":
            var event = Rafiki_V1_Event()
            event.childID = "c_a"
            event.ordinal = 1
            event.turnEnd = .with { if let tokens { $0.usage.cacheReadTokens = tokens } }
            return try .stream(tokens == nil ? [] : [event], .silent)
        case "Spawn":
            return try .unary(
                Rafiki_V1_SpawnResponse.with {
                    $0.childID = "c_new"
                    $0.warnings = ["careful"]
                })
        case "Send": return try .unary(Rafiki_V1_SendResponse())
        case "Kill": return try .error(409, code: "failed_precondition", reason: "child_exited")
        case "Close": return try .unary(Rafiki_V1_CloseResponse())
        case "SetLabels": return try .unary(Rafiki_V1_SetLabelsResponse())
        case "Rename": return try .unary(Rafiki_V1_RenameResponse())
        case "SetSettings":
            return try .unary(Rafiki_V1_SetSettingsResponse.with { $0.warnings = warnings })
        case "SetRouting": return try .unary(Rafiki_V1_SetRoutingResponse())
        default: return try .error(404, code: "not_found")
        }
    }
}

private let steps: Set<String> = [
    "Send", "Spawn", "SetLabels", "Kill", "Close", "Rename", "SetSettings", "SetRouting",
]

private func written(_ server: StubServer) -> [String] {
    server.requests.map(\.method).filter { steps.contains($0) }
}

@MainActor
private func agent(kind: String = "claude") -> Agent {
    Agent(
        id: "c_a", name: "alpha", model: "m", kind: kind, cwd: "/", parentID: nil, isNative: false,
        status: "idle", display: .idle, waitingOn: "", message: "", costUSD: nil)
}

private func defaults() -> UserDefaults { UserDefaults(suiteName: "fork.\(UUID())")! }

@Suite @MainActor struct AgentForkTests {
    private func edit(_ server: StubServer) async throws -> AgentEditForm {
        let form = AgentEditForm(
            agent: agent(), client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: defaults())
        await form.load()
        return form
    }

    @Test func onlyARunningClaudeAgentRestartsAndOnlyOnAnAnthropicID() {
        #expect(
            AgentFork.route(source: source(), to: "anthropic/claude-sonnet-5-6")
                == .restart("claude-sonnet-5-6"))
        #expect(AgentFork.route(source: source(), to: "anthropic/opus-latest") == .fork)
        #expect(AgentFork.route(source: source(), to: "openrouter/anthropic/claude-opus-5.6") == .fork)
        #expect(AgentFork.route(source: source { $0.status = "exited" }, to: "claude-x") == .fork)
        #expect(AgentFork.route(source: source { $0.kind = "fundi" }, to: "claude-x") == .fork)
        #expect(
            AgentFork.route(source: source { $0.model = "anthropic/opus-latest" }, to: "claude-x") == .fork)
    }

    @Test func aReplacementCarriesWhatTheSourceHad() {
        let request = AgentFork.request(source: source(), model: "m", name: "", replaces: true)
        #expect(request.kind == "fundi" && request.model == "m" && request.name.isEmpty)
        #expect(request.forkFrom.childID == "c_a" && request.forkFrom.cursor.isEmpty)
        #expect(request.cwd == "/work" && request.parentChildID == "c_p")
        #expect(request.homeExecutor == "e1" && request.executors == ["all"])
        #expect(request.secrets.items == ["gh"] && request.notify == "result")
        #expect(request.maxCost == 5 && request.maxChildren == 3)
        #expect(request.labels == ["team": "x"])
        #expect(request.preset == "default:impl" && request.presetKindOverride)
        #expect(request.carrySchedulesFrom == "c_a" && request.adoptChildrenFrom == "c_a")
    }

    @Test func aCloneLeavesSubagentsAndSchedules() {
        let request = AgentFork.request(
            source: source {
                $0.clearMaxCost()
                $0.executorSet.items = ["e2"]
            }, model: "m", name: "beta", replaces: false)
        #expect(request.name == "beta")
        #expect(request.carrySchedulesFrom.isEmpty && request.adoptChildrenFrom.isEmpty)
        #expect(!request.hasMaxCost)
        // It may not use the tools of the machine that runs Claude Code.
        #expect(request.homeExecutor.isEmpty && request.executors == ["e2"])
    }

    @Test func aForkCarriesClaudeToolsOnlyToAClaudeTarget() {
        let with = source {
            $0.claudeMcpServers.items = ["claude_docs", "linear/docs"]
            $0.claudeTools.items = ["Read"]
        }
        let claude = AgentFork.request(
            source: with, model: "m", name: "", replaces: false, kind: "claude")
        #expect(claude.kind == "claude")
        #expect(claude.claudeMcpServers.items == ["claude_docs", "linear/docs"])
        #expect(claude.claudeTools.items == ["Read"])

        let fundi = AgentFork.request(source: with, model: "m", name: "", replaces: false)
        #expect(fundi.kind == "fundi" && !fundi.hasClaudeMcpServers && !fundi.hasClaudeTools)
    }

    @Test func aClaudeTargetTurnsAbsentSourceListsIntoAllAndKeepsEmptyEmpty() {
        let absent = AgentFork.request(
            source: source(), model: "m", name: "", replaces: false, kind: "claude")
        #expect(absent.hasClaudeMcpServers && absent.claudeMcpServers.items == ["all"])
        #expect(absent.hasClaudeTools && absent.claudeTools.items == ["all"])

        let none = AgentFork.request(
            source: source {
                $0.claudeMcpServers.items = []
                $0.claudeTools.items = []
            }, model: "m", name: "", replaces: false, kind: "claude")
        #expect(none.hasClaudeMcpServers && none.claudeMcpServers.items.isEmpty)
        #expect(none.hasClaudeTools && none.claudeTools.items.isEmpty)
    }

    @Test func aClaudeTargetOfANonClaudeSourceLeavesTheListsAbsent() {
        let request = AgentFork.request(
            source: source { $0.kind = "fundi" }, model: "m", name: "", replaces: false, kind: "claude")
        #expect(request.kind == "claude")
        #expect(!request.hasClaudeMcpServers && !request.hasClaudeTools)
    }

    @Test func anAgentThatCannotBeCopiedIsRefused() {
        #expect(AgentFork.refusal(source()) == nil)
        #expect(AgentFork.refusal(source { $0.kind = "script" }) != nil)
        #expect(AgentFork.refusal(source { $0.labels["rafiki/sandbox"] = "1" }) != nil)
        #expect(AgentFork.forkModel(of: source { $0.model = "claude-x" }) == "anthropic/claude-x")
        #expect(AgentFork.forkModel(of: source()) == "anthropic/claude-opus-5-6")
    }

    @Test func aRestartKeepsTheAgent() async throws {
        let server = try await server()
        let form = try await edit(server)
        form.model = "anthropic/claude-sonnet-5-6"
        #expect(form.modelChange?.hasPrefix("The agent restarts") == true)
        await form.save()
        #expect(form.isDone && form.replacement == nil && !form.hasChanges)
        #expect(written(server) == ["Send"])
        let send = try #require(server.requests.first { $0.method == "Send" })
        let request = try send.message(Rafiki_V1_SendRequest.self)
        #expect(request.mode == .prompt && request.blocks.map(\.text.text) == ["/model claude-sonnet-5-6"])
    }

    @Test func anotherModelReplacesTheAgentAfterTheOtherChanges() async throws {
        let server = try await server(tokens: 1000)
        let form = try await edit(server)
        form.name = "beta"
        form.model = "openrouter/z/glm"
        #expect(form.modelChange?.contains("does not use the Claude subscription") == true)
        await form.save()
        #expect(form.isDone && form.replacement == "c_new" && form.notices == ["careful"])
        #expect(
            written(server) == [
                "Rename", "Spawn", "Kill", "Close", "Rename", "SetSettings", "SetRouting",
            ])
    }

    @Test func aWarnedSaveThatReplacesTheAgentDropsTheWarning() async throws {
        let server = try await server(warnings: ["the new tools apply when the background tasks end"])
        let form = try await edit(server)
        form.onlyResults = false
        form.model = "openrouter/z/glm"
        await form.save()
        #expect(form.isDone && form.replacement == "c_new")
        #expect(!form.hasWarnings && form.warnings.isEmpty)
        #expect(form.blocksDismissal)
    }

    @Test func aFailedForkLeavesTheSource() async throws {
        let server = try await server(refuse: "Spawn")
        let form = try await edit(server)
        form.model = "openrouter/z/glm"
        await form.save()
        #expect(!form.isDone && form.error != nil && form.replacement == nil && form.hasChanges)
        #expect(written(server) == ["Spawn"])
    }

    @Test func aSourceThatStaysOpenKeepsItsName() async throws {
        let server = try await server(refuse: "Close")
        let form = try await edit(server)
        form.model = "openrouter/z/glm"
        await form.save()
        #expect(form.isDone && form.replacement == "c_new")
        #expect(form.notices.contains { $0.hasPrefix("The old agent is still open") })
        #expect(!written(server).contains("Rename"))
    }

    @Test func aProtectedSourceIsUnprotectedBeforeItIsStopped() async throws {
        let protected = source { $0.labels[CloseProtection.label] = CloseProtection.setValue }
        let refusing = try await server(protected, refuse: "SetLabels")
        let server = try await server(protected)
        let form = try await edit(server)
        form.model = "openrouter/z/glm"
        await form.save()
        #expect(Array(written(server).prefix(5)) == ["Spawn", "SetLabels", "Kill", "Close", "Rename"])
        let labels = try #require(server.requests.first { $0.method == "SetLabels" })
            .message(Rafiki_V1_SetLabelsRequest.self)
        #expect(labels.childID == "c_a" && labels.remove == [CloseProtection.label])

        let second = try await edit(refusing)
        second.model = "openrouter/z/glm"
        await second.save()
        #expect(second.notices.contains { $0.hasPrefix("The old agent is still open") })
        #expect(!written(refusing).contains("Kill") && !written(refusing).contains("Rename"))
    }

    @Test func aConversationThatDoesNotFitIsNotForked() async throws {
        let server = try await server(tokens: 310_000)
        let form = try await edit(server)
        form.model = "openrouter/z/glm"
        await form.save()
        #expect(form.error?.contains("310K tokens") == true && form.error?.contains("200K") == true)
        #expect(written(server).isEmpty)
        #expect(AgentFork.overflow(tokens: nil, window: 10) == nil)
        #expect(AgentFork.overflow(tokens: 10, window: nil) == nil)
        #expect(AgentFork.overflow(tokens: 10, window: 10) == nil)
    }

    @Test func aCloneIsASpawnAndNothingElse() async throws {
        let server = try await server()
        let form = AgentCloneForm(
            agent: agent(), client: try RafikiClient(baseURL: server.url, token: "t"),
            defaults: defaults())
        #expect(!form.canSubmit)
        await form.load()
        #expect(form.name == "alpha-copy" && form.model == "anthropic/claude-opus-5-6")
        #expect(form.isClaude && form.canSubmit)
        await form.submit()
        #expect(form.cloneID == "c_new" && form.notices == ["careful"] && !form.canSubmit)
        #expect(written(server) == ["Spawn"])
    }

    @Test func aReplacementTakesThePin() {
        let server = UUID()
        let pins = PinnedAgents(defaults: defaults())
        pins.toggle("a", server: server)
        pins.toggle("b", server: server)
        pins.replace("a", with: "c", server: server)
        pins.replace("x", with: "y", server: server)
        #expect(pins.isPinned("c", server: server) && !pins.isPinned("a", server: server))
        #expect(!pins.isPinned("y", server: server))
    }
}
