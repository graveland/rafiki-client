import Foundation
import RafikiSDK
import Synchronization
import Testing

@testable import RafikiKit

private func child(_ change: (inout Rafiki_V1_ChildSummary) -> Void = { _ in }) -> Rafiki_V1_ChildSummary {
    .with {
        $0.childID = "c_a"
        $0.name = "alpha"
        $0.kind = "fundi"
        $0.maxCost = 5
        $0.maxChildren = 10
        $0.executorSet.items = ["e1"]
        $0.secretSet = ["gh", "npm"]
        $0.providerKeys.keys = ["openrouter": "work"]
        change(&$0)
    }
}

private func claudeChild(
    _ change: (inout Rafiki_V1_ChildSummary) -> Void = { _ in }
) -> Rafiki_V1_ChildSummary {
    child {
        $0.kind = "claude"
        change(&$0)
    }
}

private let pendingToolsWarning =
    "the new tools apply when claude's background tasks end (1 running: 1 command); "
    + "to apply them now, kill the agent and resume it"

private func toolListing() -> ClaudeToolListing {
    ClaudeToolListing(
        servers: [
            ClaudeToolListing.Server(
                name: "claude_docs", shortName: "claude_docs", status: "connected",
                tools: [ClaudeToolListing.Tool(name: "search", bytes: 400)]),
            ClaudeToolListing.Server(
                name: "claude_ai_Linear", shortName: "linear", status: "connected",
                tools: [
                    ClaudeToolListing.Tool(name: "list", bytes: 400),
                    ClaudeToolListing.Tool(name: "create", bytes: 800),
                ]),
        ],
        builtins: [
            ClaudeToolListing.Tool(name: "Skill", bytes: 400),
            ClaudeToolListing.Tool(name: "Bash", bytes: 800),
        ])
}

private func server(
    _ summary: Rafiki_V1_ChildSummary = child(), refuse: String? = nil, warnings: [String] = []
) async throws -> StubServer {
    try await StubServer { request in
        if request.method == refuse { return try .error(400, code: "invalid_argument") }
        switch request.method {
        case "GetChild":
            return try .unary(Rafiki_V1_GetChildResponse.with { $0.child = summary })
        case "ListExecutors":
            return try .unary(
                Rafiki_V1_ListExecutorsResponse.with {
                    $0.rows = ["e1", "e2"].map { id in
                        .with {
                            $0.id = id
                            $0.machine = "m-\(id)"
                            $0.connected = true
                            $0.eligible = true
                        }
                    }
                })
        case "ListSecretDefinitions":
            return try .unary(
                Rafiki_V1_ListSecretDefinitionsResponse.with {
                    $0.rows = ["npm", "gh", "aws"].map { name in .with { $0.name = name } }
                })
        case "ListProviderKeys":
            return try .unary(
                Rafiki_V1_ListProviderKeysResponse.with {
                    $0.rows = ["work", "home"].map { name in
                        .with {
                            $0.provider = "openrouter"
                            $0.name = name
                        }
                    }
                })
        case "Rename": return try .unary(Rafiki_V1_RenameResponse())
        case "SetBudget": return try .unary(Rafiki_V1_SetBudgetResponse())
        case "SetSettings":
            return try .unary(Rafiki_V1_SetSettingsResponse.with { $0.warnings = warnings })
        case "SetRouting":
            return try .unary(Rafiki_V1_SetRoutingResponse.with { $0.routing = "prefer=a" })
        default: return try .error(404, code: "not_found")
        }
    }
}

@MainActor
private func form(_ server: StubServer, kind: String = "fundi") async throws -> AgentEditForm {
    let agent = Agent(
        id: "c_a", name: "alpha", model: "m", kind: kind, cwd: "/", parentID: nil, isNative: false,
        status: "idle", display: .idle, waitingOn: "", message: "", costUSD: nil)
    let form = AgentEditForm(
        agent: agent, client: try RafikiClient(baseURL: server.url, token: "t"),
        defaults: UserDefaults(suiteName: "edit.\(UUID())")!)
    await form.load()
    return form
}

private func writes(_ server: StubServer) -> [StubServer.Request] {
    server.requests.filter { $0.method.hasPrefix("Set") || $0.method == "Rename" }
}

@MainActor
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

@Suite @MainActor struct AgentEditFormTests {
    @Test func itOpensOnWhatTheDaemonHolds() async throws {
        let form = try await form(server())
        #expect(form.isLoaded && !form.hasChanges && form.problem == nil)
        #expect(form.closeTitle == "Cancel" && !form.blocksDismissal)
        #expect(form.name == "alpha" && form.budget == "5" && form.maxChildren == "10")
        #expect(form.secrets.names == ["gh", "npm"] && form.secretsSummary == "gh, npm")
        #expect(form.chosenExecutors == ["e1"] && !form.allExecutors)
        #expect(form.executors.map(\.title) == ["m-e1", "m-e2"])
        #expect(form.keyNames == ["openrouter": ["home", "work"]])
        #expect(form.contextWarning == "default" && !form.onlyResults)
    }

    @Test func onlyChangesAreSent() async throws {
        let server = try await server()
        let form = try await form(server)
        form.budget = ""
        #expect(form.hasChanges)
        await form.save()
        #expect(form.isDone && !form.hasChanges)
        #expect(form.closeTitle == "Done" && form.blocksDismissal)
        let sent = writes(server)
        #expect(sent.map(\.method) == ["SetBudget"])
        let request = try sent[0].message(Rafiki_V1_SetBudgetRequest.self)
        #expect(request.hasMaxCost && request.maxCost == 0 && !request.hasMaxChildren)
    }

    @Test func theSecretsOfTheServerCanBeTicked() async throws {
        let server = try await server()
        let form = try await form(server)
        #expect(form.secretNames == ["aws", "gh", "npm"])
        // Unticked and ticked again is no change, although the order is another.
        form.secrets.toggle("gh")
        form.secrets.toggle("gh")
        #expect(form.secrets.names == ["npm", "gh"] && !form.hasChanges)
        form.secrets.toggle("aws")
        await form.save()
        let sent = try writes(server)[0].message(Rafiki_V1_SetSettingsRequest.self)
        #expect(sent.secrets.items == ["npm", "gh", "aws"])
    }

    @Test func everythingCanChangeInOneSave() async throws {
        let server = try await server()
        let form = try await form(server)
        form.name = " beta "
        form.maxChildren = "0"
        form.setExecutor("e2", chosen: true)
        form.secrets.names = []
        #expect(form.secretsSummary == "None")
        form.onlyResults = true
        form.contextWarning = "0.6"
        form.providerKeys["openrouter"] = "home"
        form.routingChange = "prefer=a"
        await form.save()
        #expect(form.isDone && !form.hasChanges && form.routing == "prefer=a")
        let sent = writes(server)
        #expect(sent.map(\.method) == ["Rename", "SetBudget", "SetSettings", "SetRouting"])
        #expect(try sent[0].message(Rafiki_V1_RenameRequest.self).name == "beta")
        let budget = try sent[1].message(Rafiki_V1_SetBudgetRequest.self)
        #expect(budget.hasMaxChildren && budget.maxChildren == 0 && !budget.hasMaxCost)
        let settings = try sent[2].message(Rafiki_V1_SetSettingsRequest.self)
        #expect(settings.executors.items == ["e1", "e2"])
        #expect(settings.hasSecrets && settings.secrets.items.isEmpty)
        #expect(settings.notify == "result" && settings.contextWarning == "0.6")
        #expect(settings.providerKeys.keys == ["openrouter": "home"])
    }

    @Test func aSaveThatStopsHalfwaySendsOnlyTheRestNextTime() async throws {
        let server = try await server(refuse: "SetSettings")
        let form = try await form(server)
        form.name = "beta"
        form.onlyResults = true
        await form.save()
        #expect(!form.isDone && form.error != nil && form.hasChanges && form.onlyResults)
        await form.save()
        #expect(writes(server).map(\.method) == ["Rename", "SetSettings", "SetSettings"])
    }

    @Test func aSelectorStaysUntilExecutorsAreChosen() async throws {
        let server = try await server(child { $0.clearExecutorSet() })
        let form = try await form(server)
        #expect(form.usesSelector && !form.hasChanges && form.problem == nil)
        form.setExecutor("e2", chosen: true)
        #expect(!form.usesSelector && form.hasChanges)
        form.setExecutor("e2", chosen: false)
        #expect(form.problem == "Choose at least one executor.")
        form.allExecutors = true
        await form.save()
        let request = try writes(server)[0].message(Rafiki_V1_SetSettingsRequest.self)
        #expect(request.executors.items == ["all"])
    }

    @Test func anExecutorThatIsGoneStaysChosen() async throws {
        let form = try await form(server(child { $0.executorSet.items = ["e1", "gone"] }))
        #expect(form.executors.map(\.id) == ["e1", "e2", "gone"] && !form.hasChanges)
    }

    @Test func nonsenseIsRefused() async throws {
        let form = try await form(server())
        form.budget = "0"
        #expect(form.problem != nil)
        form.budget = "5"
        form.maxChildren = "-1"
        #expect(form.problem != nil)
        form.maxChildren = ""
        #expect(form.problem == nil && !form.hasChanges)
        form.name = " "
        #expect(form.problem == "Enter a name.")
    }

    @Test func aFailedReadCanBeTriedAgain() async throws {
        let form = try await form(server(refuse: "GetChild"))
        #expect(!form.isLoaded && form.error != nil && !form.hasChanges)
    }

    @Test func claudeToolsSendOnlyTheListThatChanged() async throws {
        let server = try await server(
            claudeChild {
                $0.claudeMcpServers.items = ["claude_docs"]
                $0.claudeTools.items = ["Skill"]
            })
        let form = try await form(server, kind: "claude")
        #expect(form.isClaude && !form.hasChanges && form.claudeSelection == nil)
        #expect(form.claudeServers == ["claude_docs"] && form.claudeTools == ["Skill"])
        #expect(form.claudeToolsSummary == "claude_docs; built-in Skill")

        form.installClaudeListing(toolListing())
        #expect(form.claudeSelection != nil && !form.hasChanges)
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(form.hasChanges)
        await form.save()
        #expect(form.isDone && !form.hasChanges)
        let sent = writes(server)
        #expect(sent.map(\.method) == ["SetSettings"])
        let settings = try sent[0].message(Rafiki_V1_SetSettingsRequest.self)
        #expect(settings.hasClaudeMcpServers)
        #expect(settings.claudeMcpServers.items == ["claude_docs", "linear"])
        #expect(!settings.hasClaudeTools)
        #expect(form.claudeServers == ["claude_docs", "linear"] && form.claudeTools == ["Skill"])
    }

    @Test func anAbsentClaudeListSendsTheExactChoiceOnlyWhenChanged() async throws {
        let server = try await server(claudeChild())
        let form = try await form(server, kind: "claude")
        #expect(form.claudeServers == nil && form.claudeTools == nil)
        #expect(form.claudeToolsSummary == "all")
        form.installClaudeListing(toolListing())
        #expect(!form.hasChanges)
        form.claudeSelection?.switchBuiltin("Bash", chosen: false)
        await form.save()
        let settings = try writes(server)[0].message(Rafiki_V1_SetSettingsRequest.self)
        #expect(!settings.hasClaudeMcpServers)
        #expect(settings.hasClaudeTools && settings.claudeTools.items == ["Skill"])
    }

    @Test func anEmptyClaudeListSendsWhatWasChosen() async throws {
        let server = try await server(
            claudeChild {
                $0.claudeMcpServers.items = []
                $0.claudeTools.items = []
            })
        let form = try await form(server, kind: "claude")
        #expect(form.claudeServers == [] && form.claudeTools == [])
        #expect(form.claudeToolsSummary == "none")
        form.installClaudeListing(toolListing())
        #expect(!form.hasChanges)
        #expect(form.claudeSelection?.servers.allSatisfy { $0.state == .off } == true)
        form.claudeSelection?.switchServer("claude_docs", chosen: true)
        await form.save()
        let settings = try writes(server)[0].message(Rafiki_V1_SetSettingsRequest.self)
        #expect(settings.hasClaudeMcpServers && settings.claudeMcpServers.items == ["claude_docs"])
        #expect(!settings.hasClaudeTools)
    }

    @Test func aClaudeToolsSaveSendsOnlyTheListsThatChanged() async throws {
        let server = try await server(
            claudeChild {
                $0.claudeMcpServers.items = ["claude_docs"]
                $0.claudeTools.items = ["Skill"]
            })
        let form = try await form(server, kind: "claude")
        form.installClaudeListing(toolListing())
        #expect(!form.changesClaudeTools && form.claudeRestartNotice(isExited: false) == nil)
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(form.changesClaudeTools)
        #expect(form.claudeRestartNotice(isExited: true) == nil)
        #expect(
            form.claudeRestartNotice(isExited: false)
                == "Claude restarts when this turn ends and reads the conversation again at full price."
        )
        #expect(await form.saveClaudeTools())
        #expect(!form.isDone && !form.hasChanges && form.error == nil)
        #expect(form.claudeServers == ["claude_docs", "linear"] && form.claudeTools == ["Skill"])
        #expect(form.claudeToolsSummary == "claude_docs, linear; built-in Skill")
        let sent = writes(server)
        #expect(sent.map(\.method) == ["SetSettings"])
        let settings = try sent[0].message(Rafiki_V1_SetSettingsRequest.self)
        #expect(settings.childID == "c_a")
        #expect(settings.hasClaudeMcpServers)
        #expect(settings.claudeMcpServers.items == ["claude_docs", "linear"])
        #expect(!settings.hasClaudeTools)
        #expect(await form.saveClaudeTools())
        #expect(writes(server).count == 1)
    }

    @Test func choosingNoneSendsAnEmptyListNotAnAbsentOne() async throws {
        let server = try await server(claudeChild())
        let form = try await form(server, kind: "claude")
        form.installClaudeListing(toolListing())
        form.claudeSelection?.switchBuiltins(false)
        #expect(await form.saveClaudeTools())
        let settings = try writes(server)[0].message(Rafiki_V1_SetSettingsRequest.self)
        #expect(!settings.hasClaudeMcpServers)
        #expect(settings.hasClaudeTools && settings.claudeTools.items.isEmpty)
        #expect(form.claudeTools == [] && form.claudeServers == nil)
        #expect(form.claudeToolsSummary == "no built-in tools")
    }

    @Test func aFailedClaudeToolsSaveSaysWhyAndKeepsTheChange() async throws {
        let server = try await server(
            claudeChild { $0.claudeTools.items = [] }, refuse: "SetSettings")
        let form = try await form(server, kind: "claude")
        form.installClaudeListing(toolListing())
        form.claudeSelection?.switchBuiltin("Skill", chosen: true)
        #expect(form.changesClaudeTools && form.claudeTools == [])
        let took = await form.saveClaudeTools()
        #expect(!took)
        #expect(form.error != nil && form.changesClaudeTools && form.claudeTools == [])
        #expect(form.claudeSelection?.toolsToSend == ["Skill"])
    }

    @Test func aFormSaveKeepsTheServerWarningAsAWarning() async throws {
        let server = try await server(
            claudeChild {
                $0.claudeMcpServers.items = ["claude_docs"]
                $0.claudeTools.items = ["Skill"]
            }, warnings: [pendingToolsWarning])
        let form = try await form(server, kind: "claude")
        form.installClaudeListing(toolListing())
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        await form.save()
        #expect(form.isDone && form.error == nil && !form.hasChanges)
        #expect(form.hasWarnings && form.warnings == [pendingToolsWarning])
        #expect(form.closeTitle == "Done" && form.blocksDismissal)
        form.name = "beta"
        #expect(form.hasChanges && form.closeTitle == "Cancel")
        await form.save()
        #expect(form.isDone && !form.hasChanges && form.closeTitle == "Done")
    }

    @Test func aFailedReadShowsItsErrorOnce() async throws {
        let failedServer = try await server(refuse: "GetChild")
        let failed = try await form(failedServer)
        #expect(!failed.isLoaded && failed.error != nil && !failed.showsClaudeToolsStatus)
        let warnedServer = try await server(warnings: [pendingToolsWarning])
        let warned = try await form(warnedServer)
        #expect(warned.isLoaded && !warned.showsClaudeToolsStatus)
        warned.contextWarning = "0.6"
        await warned.save()
        #expect(warned.error == nil && warned.hasWarnings && warned.showsClaudeToolsStatus)
        let refusing = try await server(refuse: "SetSettings")
        let refused = try await form(refusing)
        refused.contextWarning = "0.6"
        await refused.save()
        #expect(refused.isLoaded && refused.error != nil && refused.showsClaudeToolsStatus)
    }

    @Test func aRepeatedWarningIsShownOnce() async throws {
        let server = try await server(
            claudeChild {
                $0.claudeMcpServers.items = ["claude_docs"]
                $0.claudeTools.items = ["Skill"]
            }, warnings: [pendingToolsWarning])
        let form = try await form(server, kind: "claude")
        form.installClaudeListing(toolListing())
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(await form.saveClaudeTools())
        form.claudeSelection?.switchServer("claude_docs", chosen: false)
        #expect(await form.saveClaudeTools())
        #expect(writes(server).count == 2)
        #expect(form.error == nil && form.warnings == [pendingToolsWarning])
    }

    @Test func aWarningStaysWhileTheChecklistListsAgain() async throws {
        let listed = Mutex(0)
        let daemon = try await StubServer { request in
            switch request.method {
            case "GetChild":
                return try .unary(
                    Rafiki_V1_GetChildResponse.with {
                        $0.child = claudeChild {
                            $0.claudeMcpServers.items = ["claude_docs"]
                            $0.claudeTools.items = ["Skill"]
                        }
                    })
            case "ListExecutors": return try .unary(Rafiki_V1_ListExecutorsResponse())
            case "ListProviderKeys": return try .unary(Rafiki_V1_ListProviderKeysResponse())
            case "SetSettings":
                return try .unary(
                    Rafiki_V1_SetSettingsResponse.with { $0.warnings = [pendingToolsWarning] })
            case "ListClaudeTools":
                let answer = listed.withLock { value in
                    defer { value += 1 }
                    return value
                }
                if answer > 0 { return try .error(503, code: "unavailable") }
                return try .unary(
                    Rafiki_V1_ListClaudeToolsResponse.with {
                        $0.servers = [
                            .with {
                                $0.name = "claude_docs"
                                $0.shortName = "claude_docs"
                                $0.status = "connected"
                            }
                        ]
                    })
            default: return try .error(404, code: "not_found")
            }
        }
        let form = try await form(daemon, kind: "claude")
        form.installClaudeListing(toolListing())
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(await form.saveClaudeTools())
        #expect(form.warnings == [pendingToolsWarning])
        let store = ClaudeToolStore(client: form.client)
        store.load(childID: form.id)
        #expect(
            await waitUntil {
                if case .loaded = store.state { return true } else { return false }
            })
        store.load(childID: form.id, refresh: true)
        #expect(store.state == .loading && form.hasWarnings)
        #expect(
            await waitUntil {
                if case .failed = store.state { return true } else { return false }
            })
        #expect(form.error == nil && form.warnings == [pendingToolsWarning] && form.hasWarnings)
    }

    @Test func theChecklistSaveShowsTheServerWarningAndIsNotAnError() async throws {
        let server = try await server(
            claudeChild {
                $0.claudeMcpServers.items = ["claude_docs"]
                $0.claudeTools.items = ["Skill"]
            }, warnings: [pendingToolsWarning])
        let form = try await form(server, kind: "claude")
        form.installClaudeListing(toolListing())
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(await form.saveClaudeTools())
        #expect(form.error == nil && !form.changesClaudeTools)
        #expect(form.hasWarnings && form.warnings == [pendingToolsWarning])
    }

    @Test func aWarningStaysUntilTheFormClosesEvenAfterASaveWithoutOne() async throws {
        let count = Mutex(0)
        let daemon = try await StubServer { request in
            switch request.method {
            case "GetChild":
                return try .unary(Rafiki_V1_GetChildResponse.with { $0.child = claudeChild() })
            case "ListExecutors": return try .unary(Rafiki_V1_ListExecutorsResponse())
            case "ListProviderKeys": return try .unary(Rafiki_V1_ListProviderKeysResponse())
            case "SetSettings":
                let sent = count.withLock { value in
                    defer { value += 1 }
                    return value
                }
                return try .unary(
                    Rafiki_V1_SetSettingsResponse.with {
                        $0.warnings = sent == 0 ? [pendingToolsWarning] : []
                    })
            default: return try .error(404, code: "not_found")
            }
        }
        let form = try await form(daemon, kind: "claude")
        form.installClaudeListing(toolListing())
        form.claudeSelection?.switchServer("claude_docs", chosen: false)
        #expect(await form.saveClaudeTools())
        #expect(form.warnings == [pendingToolsWarning])
        form.claudeSelection?.switchBuiltin("Bash", chosen: false)
        #expect(await form.saveClaudeTools())
        #expect(form.error == nil && form.warnings == [pendingToolsWarning])
    }

    @Test func theMachineComesFromTheStoredExecutorsNotTheUnsavedChoice() async throws {
        let daemon = try await server(claudeChild { $0.executorSet.items = ["e1"] })
        let edit = try await form(daemon, kind: "claude")
        #expect(edit.claudeMachine == "m-e1")
        edit.setExecutor("e2", chosen: true)
        edit.setExecutor("e1", chosen: false)
        #expect(edit.claudeMachine == "m-e1")

        let absent = try await form(server(claudeChild { $0.clearExecutorSet() }), kind: "claude")
        #expect(absent.claudeMachine == "the machine")
        #expect(absent.executors.count == 2)
    }

    @Test func aDiscardedClaudeChoiceIsNotSentByTheFormsSave() async throws {
        let server = try await server(claudeChild())
        let form = try await form(server, kind: "claude")
        form.installClaudeListing(toolListing())
        form.claudeSelection?.switchBuiltin("Bash", chosen: false)
        #expect(form.hasChanges && form.changesClaudeTools)
        form.discardClaudeTools()
        #expect(!form.hasChanges && !form.changesClaudeTools)
        #expect(form.claudeTools == nil)
        await form.save()
        #expect(writes(server).isEmpty)
    }

    @Test func aListingRefreshThenACloseDoesNotKeepTheAbandonedEdit() async throws {
        let server = try await server(claudeChild { $0.claudeMcpServers.items = ["claude_docs"] })
        let form = try await form(server, kind: "claude")
        form.installClaudeListing(toolListing())
        form.claudeSelection?.switchServer("claude_ai_Linear", chosen: true)
        #expect(form.changesClaudeTools)
        form.claudeSelection?.updateListing(toolListing())
        #expect(form.changesClaudeTools)
        form.discardClaudeTools()
        #expect(!form.changesClaudeTools)
        #expect(form.claudeSelection?.servers.first { $0.name == "claude_ai_Linear" }?.state == .off)
        #expect(form.claudeServers == ["claude_docs"])
    }

    @Test func aToggleWhileASaveIsInFlightIsNotMarkedSaved() async throws {
        let gate = DispatchSemaphore(value: 0)
        let sent = Mutex(false)
        let daemon = try await GatedServer { request in
            switch request.method {
            case "GetChild":
                return try .unary(Rafiki_V1_GetChildResponse.with { $0.child = claudeChild() })
            case "ListExecutors":
                return try .unary(
                    Rafiki_V1_ListExecutorsResponse.with {
                        $0.rows = ["e1", "e2"].map { id in
                            .with {
                                $0.id = id
                                $0.machine = "m-\(id)"
                                $0.connected = true
                                $0.eligible = true
                            }
                        }
                    })
            case "ListProviderKeys": return try .unary(Rafiki_V1_ListProviderKeysResponse())
            case "SetSettings":
                sent.withLock { $0 = true }
                gate.wait()
                return try .unary(Rafiki_V1_SetSettingsResponse())
            default: return try .error(404, code: "not_found")
            }
        }
        let client = try RafikiClient(baseURL: daemon.url, token: "t")
        defer { client.shutdown() }
        let agent = Agent(
            id: "c_a", name: "alpha", model: "m", kind: "claude", cwd: "/", parentID: nil,
            isNative: false, status: "idle", display: .idle, waitingOn: "", message: "",
            costUSD: nil)
        let form = AgentEditForm(
            agent: agent, client: client, defaults: UserDefaults(suiteName: "edit.\(UUID())")!)
        await form.load()
        #expect(form.isLoaded)
        form.installClaudeListing(toolListing())
        form.claudeSelection?.switchBuiltin("Bash", chosen: false)
        let saving = Task { await form.saveClaudeTools() }
        #expect(
            await waitUntil {
                sent.withLock { $0 }
            })
        // The operator unchecks another box while the request is in flight.
        form.claudeSelection?.switchBuiltin("Skill", chosen: false)
        gate.signal()
        #expect(await saving.value)
        #expect(form.changesClaudeTools)
        #expect(form.claudeSelection?.toolsToSend != nil)
        #expect(form.claudeSelection?.toolsToSend?.isEmpty == true)
        #expect(form.claudeTools == ["Skill"])
    }

    @Test func anotherKindHasNoClaudeSelection() async throws {
        let form = try await form(server())
        form.installClaudeListing(toolListing())
        #expect(!form.isClaude && form.claudeSelection == nil)
        #expect(form.claudeServers == nil && form.claudeTools == nil)
        #expect(form.claudeToolsSummary == "all")
    }

    @Test func theChecklistUsesTheEditFormsOwnersValues() async throws {
        let server = try await server(claudeChild())
        let edit = try await form(server, kind: "claude")
        #expect(edit.claudeReady && edit.claudeConfirmTitle == "Save")
        #expect(edit.claudeResetTitle == nil && edit.claudeListingProblem == nil)
        #expect(!edit.claudeCanConfirm && !edit.claudeBusy && !edit.claudeBlocksDismissal)
        #expect(edit.claudeWarnings.isEmpty && edit.claudeError == nil)
        if case .child(let id)? = edit.claudeListingTarget {
            #expect(id == "c_a")
        } else {
            Issue.record("expected a child target")
        }
        edit.adoptClaudeListing(toolListing())
        #expect(edit.claudeSelection != nil && !edit.changesClaudeTools)
        edit.claudeSelection?.switchServer("claude_docs", chosen: false)
        #expect(edit.claudeCanConfirm && edit.claudeBlocksDismissal)
        #expect(await edit.confirmClaudeTools())
        #expect(!edit.changesClaudeTools && edit.claudeServers == ["linear"])
        edit.adoptClaudeListing(toolListing())
        #expect(edit.claudeSelection != nil && !edit.changesClaudeTools)
    }
}
