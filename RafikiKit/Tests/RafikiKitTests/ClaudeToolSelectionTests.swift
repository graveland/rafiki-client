import Foundation
import RafikiSDK
import Synchronization
import Testing

@testable import RafikiKit

private func tool(_ name: String, bytes: Int64 = 400) -> ClaudeToolListing.Tool {
    ClaudeToolListing.Tool(name: name, bytes: bytes)
}

private func server(
    _ name: String, short: String, status: String = "connected",
    tools: [ClaudeToolListing.Tool] = []
) -> ClaudeToolListing.Server {
    ClaudeToolListing.Server(name: name, shortName: short, status: status, tools: tools)
}

private let listing = ClaudeToolListing(
    servers: [
        server("claude_docs", short: "claude_docs", tools: [tool("search"), tool("read")]),
        server(
            "claude_ai_Linear", short: "linear",
            tools: [tool("list", bytes: 800), tool("create", bytes: 800)]),
        server("github", short: "github", status: "needs-auth"),
    ],
    builtins: [tool("Skill"), tool("WebSearch"), tool("Bash")])

private struct Broken: LocalizedError {
    var errorDescription: String? { "The pipe is closed." }
}

@Suite struct ClaudeToolSelectionTests {
    @Test func serversShowTheirStateWithCountsAndSizes() {
        let selection = ClaudeToolSelection(
            listing: listing,
            servers: ["claude_docs", "claude_ai_Linear/create"],
            tools: ["Skill"])
        let rows = selection.servers
        #expect(rows.map(\.state) == [.on, .some, .off])
        #expect(rows.map(\.isHere) == [true, true, true])
        #expect(rows.map(\.title) == ["claude_docs", "linear", "github"])

        let docs = rows[0]
        #expect(docs.chosenCount == 2 && docs.totalCount == 2)
        #expect(docs.chosenBytes == 800 && docs.totalBytes == 800)
        #expect(docs.countText == "2 of 2 tools" && docs.sizeText == "~200")

        let linear = rows[1]
        #expect(linear.chosenCount == 1 && linear.totalCount == 2)
        #expect(linear.chosenBytes == 800 && linear.totalBytes == 1600)
        #expect(linear.countText == "1 of 2 tools")

        let github = rows[2]
        #expect(github.status == "needs-auth" && github.countText == "0 of 0 tools")

        #expect(selection.builtinsState == .some)
        #expect(selection.chosenBuiltinCount == 1 && selection.builtinCount == 3)
        #expect(selection.chosenBuiltinBytes == 400 && selection.builtinBytes == 1200)
        #expect(selection.chosenCount == 4 && selection.totalCount == 7)
        #expect(selection.chosenBytes == 2000 && selection.totalBytes == 3600)
        #expect(selection.chosenSizeText == "~500" && selection.totalSizeText == "~900")
    }

    @Test func absentMeansEverythingAndEmptyMeansNone() {
        let all = ClaudeToolSelection(listing: listing, servers: nil, tools: nil)
        #expect(all.servers.allSatisfy { $0.state == .on })
        #expect(all.builtinsState == .on)
        #expect(all.serverEntries == ["claude_docs", "linear", "github"])
        #expect(all.toolEntries == ["Skill", "WebSearch", "Bash"])
        #expect(all.serversToSend == nil && all.toolsToSend == nil)

        let none = ClaudeToolSelection(listing: listing, servers: [], tools: [])
        #expect(none.servers.allSatisfy { $0.state == .off })
        #expect(none.builtinsState == .off)
        #expect(none.serverEntries.isEmpty && none.toolEntries.isEmpty)
        #expect(none.serversToSend == nil && none.toolsToSend == nil)
    }

    @Test func theAllSentinelChoosesEverythingLikeAnAbsentList() {
        let all = ClaudeToolSelection(listing: listing, servers: ["all"], tools: ["all"])
        #expect(all.servers.allSatisfy { $0.state == .on } && all.builtinsState == .on)
        #expect(all.serversToSend == nil && all.toolsToSend == nil)
    }

    @Test func switchingAServerAndOneToolChangesTheEntries() {
        var selection = ClaudeToolSelection(listing: listing, servers: [], tools: [])
        selection.switchServer("claude_docs", chosen: true)
        #expect(selection.servers[0].state == .on && selection.servers[0].chosenCount == 2)
        #expect(selection.serverEntries == ["claude_docs"])

        selection.switchTool("read", ofServer: "claude_docs", chosen: false)
        #expect(selection.servers[0].state == .some && selection.servers[0].chosenCount == 1)
        #expect(selection.serverEntries == ["claude_docs/search"])

        selection.switchTool("read", ofServer: "claude_docs", chosen: true)
        #expect(selection.servers[0].state == .on && selection.serverEntries == ["claude_docs"])

        selection.switchServer("claude_docs", chosen: false)
        #expect(selection.servers[0].state == .off && selection.serverEntries.isEmpty)

        // A server without tools can still be chosen.
        selection.switchServer("github", chosen: true)
        #expect(selection.servers[2].state == .on && selection.serverEntries == ["github"])
    }

    @Test func switchingBuiltinsChoosesOneOrAll() {
        var selection = ClaudeToolSelection(listing: listing, servers: [], tools: ["Skill"])
        #expect(selection.builtinsState == .some && selection.chosenBuiltinCount == 1)
        selection.switchBuiltin("WebSearch", chosen: true)
        selection.switchBuiltin("Bash", chosen: true)
        #expect(selection.builtinsState == .on && selection.toolEntries == ["Skill", "WebSearch", "Bash"])
        #expect(selection.toolsToSend == ["Skill", "WebSearch", "Bash"])
        selection.switchBuiltin("Skill", chosen: false)
        #expect(selection.builtinsState == .some && selection.toolEntries == ["WebSearch", "Bash"])
        selection.switchBuiltins(false)
        #expect(selection.builtinsState == .off && selection.toolEntries.isEmpty)
        #expect(selection.toolsToSend != nil && selection.toolsToSend?.isEmpty == true)
    }

    @Test func aSharedShortNameUsesTheFullNameWhenOneIsChosenDifferently() {
        let shared = ClaudeToolListing(
            servers: [
                server("claude_ai_Linear", short: "linear", tools: [tool("list"), tool("create")]),
                server("plugin_linear_linear", short: "linear", tools: [tool("list"), tool("create")]),
            ],
            builtins: [])
        let both = ClaudeToolSelection(listing: shared, servers: ["linear"], tools: nil)
        #expect(both.servers.map(\.state) == [.on, .on])
        #expect(both.serverEntries == ["linear"])

        let onlyOne = ClaudeToolSelection(listing: shared, servers: ["claude_ai_Linear"], tools: nil)
        #expect(onlyOne.servers.map(\.state) == [.on, .off])
        #expect(onlyOne.serverEntries == ["claude_ai_Linear"])

        let partial = ClaudeToolSelection(
            listing: shared, servers: ["claude_ai_Linear/list"], tools: nil)
        #expect(partial.servers.map(\.state) == [.some, .off])
        #expect(partial.serverEntries == ["claude_ai_Linear/list"])

        let partOfBoth = ClaudeToolSelection(listing: shared, servers: ["linear/list"], tools: nil)
        #expect(partOfBoth.servers.map(\.state) == [.some, .some])
        #expect(partOfBoth.serverEntries == ["linear/list"])
    }

    @Test func twinWholeAndPartialEntriesNameEachServer() {
        let shared = ClaudeToolListing(
            servers: [
                server("claude_ai_Linear", short: "linear", tools: [tool("list"), tool("create")]),
                server("plugin_linear_linear", short: "linear", tools: [tool("list"), tool("create")]),
            ],
            builtins: [])
        let twinWhole = ClaudeToolSelection(
            listing: shared, servers: ["claude_ai_Linear", "plugin_linear_linear/list"], tools: nil)
        #expect(twinWhole.servers.map(\.state) == [.on, .some])
        #expect(twinWhole.serverEntries == ["claude_ai_Linear", "plugin_linear_linear/list"])

        let mineWhole = ClaudeToolSelection(
            listing: shared, servers: ["claude_ai_Linear/list", "plugin_linear_linear"], tools: nil)
        #expect(mineWhole.servers.map(\.state) == [.some, .on])
        #expect(mineWhole.serverEntries == ["claude_ai_Linear/list", "plugin_linear_linear"])

        let different = ClaudeToolSelection(
            listing: shared, servers: ["claude_ai_Linear/list", "plugin_linear_linear/create"],
            tools: nil)
        #expect(different.servers.map(\.state) == [.some, .some])
        #expect(different.serverEntries == ["claude_ai_Linear/list", "plugin_linear_linear/create"])

        let alike = ClaudeToolSelection(listing: shared, servers: ["linear/list"], tools: nil)
        #expect(alike.servers.map(\.state) == [.some, .some])
        #expect(alike.serverEntries == ["linear/list"])
    }

    @Test func anExactServerNameWinsOverAShortName() {
        let twin = ClaudeToolListing(
            servers: [
                server("linear", short: "linear", tools: [tool("list"), tool("create")]),
                server("claude_ai_Linear", short: "linear", tools: [tool("list"), tool("create")]),
            ],
            builtins: [])

        // `linear` is the config server's exact name, so it names that server alone.
        let exact = ClaudeToolSelection(listing: twin, servers: ["linear"], tools: nil)
        #expect(exact.servers.map(\.state) == [.on, .off])
        #expect(exact.serverEntries == ["linear"])

        let exactPartial = ClaudeToolSelection(listing: twin, servers: ["linear/list"], tools: nil)
        #expect(exactPartial.servers.map(\.state) == [.some, .off])
        #expect(exactPartial.serverEntries == ["linear/list"])

        // The connector alone is named in full.
        let connector = ClaudeToolSelection(
            listing: twin, servers: ["claude_ai_Linear"], tools: nil)
        #expect(connector.servers.map(\.state) == [.off, .on])
        #expect(connector.serverEntries == ["claude_ai_Linear"])

        let connectorPartial = ClaudeToolSelection(
            listing: twin, servers: ["claude_ai_Linear/list"], tools: nil)
        #expect(connectorPartial.servers.map(\.state) == [.off, .some])
        #expect(connectorPartial.serverEntries == ["claude_ai_Linear/list"])

        // Both whole are named in full, because `linear` alone names only the config server.
        let both = ClaudeToolSelection(
            listing: twin, servers: ["linear", "claude_ai_Linear"], tools: nil)
        #expect(both.servers.map(\.state) == [.on, .on])
        #expect(both.serverEntries == ["linear", "claude_ai_Linear"])

        var bothWhole = ClaudeToolSelection(listing: twin, servers: [], tools: nil)
        bothWhole.switchServer("linear", chosen: true)
        bothWhole.switchServer("claude_ai_Linear", chosen: true)
        #expect(bothWhole.serverEntries == ["linear", "claude_ai_Linear"])

        // Both partial alike are named in full for the same reason.
        let bothPartial = ClaudeToolSelection(
            listing: twin, servers: ["linear/list", "claude_ai_Linear/list"], tools: nil)
        #expect(bothPartial.servers.map(\.state) == [.some, .some])
        #expect(bothPartial.serverEntries == ["linear/list", "claude_ai_Linear/list"])

        var toggled = ClaudeToolSelection(listing: twin, servers: [], tools: nil)
        toggled.switchTool("list", ofServer: "linear", chosen: true)
        toggled.switchTool("list", ofServer: "claude_ai_Linear", chosen: true)
        #expect(toggled.serverEntries == ["linear/list", "claude_ai_Linear/list"])

        // A whole twin with a partial server names each in full.
        let configWhole = ClaudeToolSelection(
            listing: twin, servers: ["linear", "claude_ai_Linear/list"], tools: nil)
        #expect(configWhole.servers.map(\.state) == [.on, .some])
        #expect(configWhole.serverEntries == ["linear", "claude_ai_Linear/list"])

        let connectorWhole = ClaudeToolSelection(
            listing: twin, servers: ["claude_ai_Linear", "linear/list"], tools: nil)
        #expect(connectorWhole.servers.map(\.state) == [.some, .on])
        #expect(connectorWhole.serverEntries == ["linear/list", "claude_ai_Linear"])
    }

    @Test func aStoredNameTheListingLacksIsKeptAndMarked() {
        let selection = ClaudeToolSelection(
            listing: listing,
            servers: ["claude_docs", "gone", "linear/absent"],
            tools: ["Skill", "OldTool"])
        let rows = selection.servers
        let gone = rows.first { $0.name == "gone" }
        #expect(gone?.isHere == false && gone?.state == .on && gone?.title == "gone")
        #expect(gone?.tools.isEmpty == true && gone?.countText == "0 of 0 tools")
        let absentTool = rows.first { $0.name == "linear/absent" }
        #expect(absentTool?.isHere == false && absentTool?.state == .on)
        #expect(rows.dropFirst(3).allSatisfy { !$0.isHere })
        #expect(selection.serverEntries == ["claude_docs", "gone", "linear/absent"])

        let oldTool = selection.builtins.first { $0.name == "OldTool" }
        #expect(oldTool?.isHere == false && oldTool?.isChosen == true)
        #expect(selection.builtinsState == .some)
        #expect(selection.toolEntries == ["Skill", "OldTool"])
        #expect(selection.serversToSend == nil && selection.toolsToSend == nil)
    }

    @Test func aKeptNameSurvivesAnotherChange() {
        var selection = ClaudeToolSelection(
            listing: listing, servers: ["claude_docs", "gone"], tools: ["Skill", "OldTool"])
        selection.switchServer("claude_docs", chosen: false)
        selection.switchBuiltin("OldTool", chosen: false)
        #expect(selection.serversToSend == ["gone"])
        #expect(selection.toolsToSend == ["Skill"])

        selection.switchServer("gone", chosen: false)
        #expect(selection.serversToSend != nil && selection.serversToSend?.isEmpty == true)
    }

    @Test func aNewListingKeepsTheChoiceAndWhatTheAgentHolds() {
        let grown = ClaudeToolListing(
            servers: listing.servers + [server("fresh", short: "fresh", tools: [tool("one")])],
            builtins: listing.builtins + [tool("NewBuiltin")])

        // Nothing changed: an absent list still chooses everything the new listing has.
        var all = ClaudeToolSelection(listing: listing, servers: nil, tools: nil)
        all.updateListing(grown)
        #expect(all.servers.map(\.name) == ["claude_docs", "claude_ai_Linear", "github", "fresh"])
        #expect(all.servers.allSatisfy { $0.state == .on } && all.builtinsState == .on)
        #expect(all.serversToSend == nil && all.toolsToSend == nil)

        // An edit made against the older listing stays; a changed list is sent as the exact
        // choice, so a server or tool the new listing adds is off.
        var edited = ClaudeToolSelection(listing: listing, servers: nil, tools: nil)
        edited.switchServer("claude_ai_Linear", chosen: false)
        edited.switchBuiltin("Bash", chosen: false)
        edited.updateListing(grown)
        #expect(edited.servers.first { $0.name == "claude_ai_Linear" }?.state == .off)
        #expect(edited.servers.first { $0.name == "fresh" }?.state == .off)
        #expect(edited.builtins.first { $0.name == "Bash" }?.isChosen == false)
        #expect(edited.builtins.first { $0.name == "NewBuiltin" }?.isChosen == false)
        #expect(edited.serversToSend == ["claude_docs", "github"])
        #expect(edited.toolsToSend == ["Skill", "WebSearch"])

        // A partial server keeps exactly the tools it had chosen.
        var partial = ClaudeToolSelection(
            listing: listing, servers: ["claude_ai_Linear/list"], tools: ["Skill"])
        partial.updateListing(grown)
        let linear = partial.servers.first { $0.name == "claude_ai_Linear" }
        #expect(linear?.state == .some && linear?.chosenCount == 1)
        #expect(partial.serversToSend == nil && partial.toolsToSend == nil)

        // Choosing none stays none, including the tools the new listing added.
        var none = ClaudeToolSelection(listing: listing, servers: nil, tools: nil)
        none.switchBuiltins(false)
        for name in ["claude_docs", "claude_ai_Linear", "github"] {
            none.switchServer(name, chosen: false)
        }
        none.updateListing(grown)
        #expect(none.serversToSend != nil && none.serversToSend?.isEmpty == true)
        #expect(none.toolsToSend != nil && none.toolsToSend?.isEmpty == true)

        // A stored name the listing lacks survives another listing too.
        var kept = ClaudeToolSelection(listing: listing, servers: ["gone"], tools: ["OldTool"])
        kept.updateListing(grown)
        #expect(kept.servers.first { $0.name == "gone" }?.isHere == false)
        #expect(kept.builtins.first { $0.name == "OldTool" }?.isHere == false)
        #expect(kept.serversToSend == nil && kept.toolsToSend == nil)
    }

    @Test func aSavedChoiceSurvivesAnotherListing() {
        let grown = ClaudeToolListing(
            servers: listing.servers + [server("fresh", short: "fresh", tools: [tool("one")])],
            builtins: listing.builtins)
        var selection = ClaudeToolSelection(listing: listing, servers: nil, tools: nil)
        selection.switchServer("claude_ai_Linear", chosen: false)
        selection.markSaved()
        #expect(selection.serversToSend == nil)
        selection.updateListing(grown)
        #expect(selection.servers.first { $0.name == "claude_ai_Linear" }?.state == .off)
        #expect(selection.servers.first { $0.name == "fresh" }?.state == .off)
        #expect(selection.serversToSend == nil && selection.toolsToSend == nil)

        // A list that did not change is still absent, so a new server joins what is all.
        var toolsOnly = ClaudeToolSelection(listing: listing, servers: nil, tools: nil)
        toolsOnly.switchBuiltin("Bash", chosen: false)
        toolsOnly.markSaved()
        toolsOnly.updateListing(grown)
        #expect(toolsOnly.servers.first { $0.name == "fresh" }?.state == .on)
        #expect(toolsOnly.serversToSend == nil && toolsOnly.toolsToSend == nil)
    }

    @Test func aBoxToggledWhileASaveIsInFlightStaysUnsaved() {
        var selection = ClaudeToolSelection(listing: listing, servers: nil, tools: nil)
        selection.switchBuiltin("Bash", chosen: false)
        let sent = selection.toolsToSend
        #expect(sent == ["Skill", "WebSearch"])
        // The operator unchecks another box while the request is in flight.
        selection.switchBuiltin("WebSearch", chosen: false)
        selection.markSaved(servers: nil, tools: sent)
        #expect(selection.toolsToSend == ["Skill"])
        #expect(selection.builtins.first { $0.name == "WebSearch" }?.isChosen == false)
        // What the agent holds is the list that was sent.
        selection.reset()
        #expect(selection.toolsToSend == nil)
        #expect(selection.builtins.first { $0.name == "WebSearch" }?.isChosen == true)
        #expect(selection.builtins.first { $0.name == "Bash" }?.isChosen == false)
    }

    @Test func aDiscardedChoiceGoesBackToWhatTheAgentHolds() {
        var selection = ClaudeToolSelection(
            listing: listing, servers: ["claude_docs"], tools: ["Skill"])
        selection.switchServer("claude_ai_Linear", chosen: true)
        selection.switchBuiltin("Bash", chosen: true)
        #expect(selection.serversToSend == ["claude_docs", "linear"])
        #expect(selection.toolsToSend == ["Skill", "Bash"])
        selection.reset()
        #expect(selection.serversToSend == nil && selection.toolsToSend == nil)
        #expect(selection.servers.first { $0.name == "claude_ai_Linear" }?.state == .off)
        #expect(selection.builtins.first { $0.name == "Bash" }?.isChosen == false)
        // A newer listing after a reset keeps the stored choice.
        selection.updateListing(listing)
        #expect(selection.serversToSend == nil && selection.toolsToSend == nil)
    }

    @Test func aListingRefreshThenADiscardGoesBackToTheOriginalStoredChoice() {
        let grown = ClaudeToolListing(
            servers: listing.servers + [server("fresh", short: "fresh", tools: [tool("one")])],
            builtins: listing.builtins + [tool("NewBuiltin")])
        var selection = ClaudeToolSelection(
            listing: listing, servers: ["claude_docs"], tools: ["Skill"])
        selection.switchServer("claude_ai_Linear", chosen: true)
        selection.switchBuiltin("Bash", chosen: true)
        selection.updateListing(grown)
        #expect(selection.serversToSend == ["claude_docs", "linear"])
        #expect(selection.toolsToSend == ["Skill", "Bash"])
        selection.reset()
        #expect(selection.serversToSend == nil && selection.toolsToSend == nil)
        #expect(selection.servers.first { $0.name == "claude_docs" }?.state == .on)
        #expect(selection.servers.first { $0.name == "claude_ai_Linear" }?.state == .off)
        #expect(selection.servers.first { $0.name == "fresh" }?.state == .off)
        #expect(selection.builtins.first { $0.name == "Skill" }?.isChosen == true)
        #expect(selection.builtins.first { $0.name == "Bash" }?.isChosen == false)
        #expect(selection.builtins.first { $0.name == "NewBuiltin" }?.isChosen == false)
    }

    @Test func aListingRefreshThenADiscardRestoresAnAbsentStoredChoice() {
        let grown = ClaudeToolListing(
            servers: listing.servers + [server("fresh", short: "fresh", tools: [tool("one")])],
            builtins: listing.builtins)
        var selection = ClaudeToolSelection(listing: listing, servers: nil, tools: nil)
        selection.switchServer("claude_ai_Linear", chosen: false)
        selection.updateListing(grown)
        #expect(selection.servers.first { $0.name == "claude_ai_Linear" }?.state == .off)
        #expect(selection.serversToSend == ["claude_docs", "github"])
        selection.reset()
        #expect(selection.serversToSend == nil && selection.toolsToSend == nil)
        #expect(selection.servers.first { $0.name == "claude_ai_Linear" }?.state == .on)
        #expect(selection.servers.first { $0.name == "fresh" }?.state == .on)
    }

    @Test func aBreakdownToolsGroupIsClaudesOwnWhenTheListingHasIt() {
        let own = ClaudeToolListing(
            servers: [server("claude_ai_Linear", short: "linear", tools: [tool("list")])],
            builtins: [tool("Skill")])
        #expect(own.ownsToolsGroup(kind: "tools", name: "claude_ai_Linear"))
        #expect(!own.ownsToolsGroup(kind: "tools", name: "rafiki"))
        #expect(!own.ownsToolsGroup(kind: "tools", name: "linear"))
        #expect(!own.ownsToolsGroup(kind: "skills", name: "claude_ai_Linear"))
    }

    @Test func theMachineIsTheAgentsOneStoredExecutorElseTheOnlyListedOne() {
        let names = ["e1": "greyshift", "e2": "studio"]
        #expect(ClaudeToolMachine.name(executors: ["e1"], names: names) == "greyshift")
        #expect(ClaudeToolMachine.name(executors: ["e9"], names: names) == "e9")
        #expect(ClaudeToolMachine.name(executors: ["all"], names: names) == nil)
        #expect(ClaudeToolMachine.name(executors: ["e1", "e2"], names: names) == nil)
        #expect(ClaudeToolMachine.name(executors: nil, names: names) == nil)
        #expect(ClaudeToolMachine.name(executors: [], names: names) == nil)
        #expect(ClaudeToolMachine.name(executors: nil, names: ["e1": "greyshift"]) == "greyshift")
        #expect(ClaudeToolMachine.name(executors: ["all"], names: ["e1": "greyshift"]) == "greyshift")
        #expect(ClaudeToolMachine.label(executors: nil, names: names) == "the machine")
        #expect(ClaudeToolMachine.label(executors: ["e1"], names: names) == "greyshift")
    }

    @Test func nothingChangedSendsNothing() {
        let stored: [([String]?, [String]?)] = [
            (nil, nil), (["all"], ["all"]), ([], []),
            (["claude_docs"], ["Skill"]), (["claude_ai_Linear/create"], ["Skill", "OldTool"]),
        ]
        for (servers, tools) in stored {
            let selection = ClaudeToolSelection(listing: listing, servers: servers, tools: tools)
            #expect(selection.serversToSend == nil && selection.toolsToSend == nil)
        }
    }

    @Test func anAbsentListSendsTheExactChoiceOnceSomethingChanged() {
        var selection = ClaudeToolSelection(listing: listing, servers: nil, tools: nil)
        selection.switchServer("github", chosen: false)
        selection.switchTool("create", ofServer: "claude_ai_Linear", chosen: false)
        selection.switchBuiltin("Bash", chosen: false)
        #expect(selection.serversToSend == ["claude_docs", "linear/list"])
        #expect(selection.toolsToSend == ["Skill", "WebSearch"])

        selection.markSaved()
        #expect(selection.serversToSend == nil && selection.toolsToSend == nil)
    }

    @Test func changingBackToWhatWasStoredSendsNothing() {
        var selection = ClaudeToolSelection(listing: listing, servers: [], tools: [])
        selection.switchServer("claude_docs", chosen: true)
        #expect(selection.serversToSend == ["claude_docs"])
        selection.switchServer("claude_docs", chosen: false)
        #expect(selection.serversToSend == nil)

        var all = ClaudeToolSelection(listing: listing, servers: nil, tools: nil)
        all.switchServer("claude_docs", chosen: false)
        all.switchServer("claude_docs", chosen: true)
        #expect(all.serversToSend == nil)
    }

    @Test func choosingNoneFromEverythingSendsAnEmptyList() {
        var servers = ClaudeToolSelection(listing: listing, servers: nil, tools: nil)
        for name in ["claude_docs", "claude_ai_Linear", "github"] {
            servers.switchServer(name, chosen: false)
        }
        #expect(servers.serversToSend != nil && servers.serversToSend?.isEmpty == true)

        var tools = ClaudeToolSelection(listing: listing, servers: nil, tools: nil)
        tools.switchBuiltins(false)
        #expect(tools.toolsToSend != nil && tools.toolsToSend?.isEmpty == true)
    }

    @Test func filteringMatchesServersAndToolsByName() {
        let selection = ClaudeToolSelection(listing: listing, servers: nil, tools: nil)
        let linear = selection.filtered("LIN")
        #expect(linear.servers.map(\.name) == ["claude_ai_Linear"])
        #expect(linear.servers[0].tools.map(\.name) == ["list", "create"])
        #expect(linear.builtins.isEmpty)

        let read = selection.filtered("read")
        #expect(read.servers.map(\.name) == ["claude_docs"])
        #expect(read.servers[0].tools.map(\.name) == ["read"])
        #expect(read.servers[0].chosenCount == 2)

        let web = selection.filtered("web")
        #expect(web.servers.isEmpty && web.builtins.map(\.name) == ["WebSearch"])

        let all = selection.filtered("  ")
        #expect(all.servers.count == 3 && all.builtins.count == 3)
    }

    @Test func summariesNameWhatIsStored() {
        #expect(ClaudeToolSelection.serverSummary(nil) == "all")
        #expect(ClaudeToolSelection.serverSummary(["all"]) == "all")
        #expect(ClaudeToolSelection.serverSummary([]) == "none")
        #expect(
            ClaudeToolSelection.serverSummary(
                ["claude_docs", "linear/a", "linear/b", "linear/c", "linear/d"])
                == "claude_docs, linear (4 tools)")
        #expect(
            ClaudeToolSelection.serverSummary(["claude_docs", "linear/a"])
                == "claude_docs, linear (1 tool)")
        #expect(ClaudeToolSelection.toolSummary(nil) == "all")
        #expect(ClaudeToolSelection.toolSummary([]) == "none")
        #expect(ClaudeToolSelection.toolSummary(["Skill", "WebSearch"]) == "Skill, WebSearch")
        #expect(ClaudeToolSelection.summary(servers: nil, tools: nil) == "all")
        #expect(ClaudeToolSelection.summary(servers: [], tools: []) == "none")
        #expect(ClaudeToolSelection.summary(servers: ["claude_docs"], tools: nil) == "claude_docs")
        #expect(
            ClaudeToolSelection.summary(servers: ["claude_docs"], tools: ["Skill"])
                == "claude_docs; built-in Skill")
        #expect(ClaudeToolSelection.summary(servers: [], tools: nil) == "no Claude servers")
    }

    @Test func plannedSummariesNameTheSourceAndTheLists() {
        let defaults = ["Skill", "WebSearch", "WebFetch", "TaskStop"]
        #expect(
            ClaudeToolSelection.plannedSummary(
                servers: ["claude_docs"], tools: defaults, source: "default")
                == "Default: claude_docs, 4 built-in")
        #expect(
            ClaudeToolSelection.plannedSummary(
                servers: ["linear"], tools: nil, source: "preset")
                == "Preset: linear, all built-in")
        #expect(
            ClaudeToolSelection.plannedSummary(
                servers: ["claude_docs"], tools: ["Skill"], source: "request")
                == "claude_docs, 1 built-in")
        #expect(
            ClaudeToolSelection.plannedSummary(servers: [], tools: [], source: "default")
                == "Default: none, none built-in")
        #expect(
            ClaudeToolSelection.plannedSummary(servers: nil, tools: ["all"], source: "preset")
                == "Preset: all, all built-in")
        #expect(ClaudeToolSelection.builtinSummary(["Skill", "Skill", ""]) == "1 built-in")
    }

    @Test func aBaselineLeavesTheChoiceAndSendsOnlyWhatDiffers() {
        var selection = ClaudeToolSelection(
            listing: listing, servers: ["claude_docs"], tools: ["Skill"])
        selection.setBaseline(servers: ["claude_docs"], tools: ["Skill"])
        #expect(selection.serversToSend == nil && selection.toolsToSend == nil)

        selection.setBaseline(servers: nil, tools: nil)
        #expect(selection.serversToSend == ["claude_docs"])
        #expect(selection.toolsToSend == ["Skill"])
        #expect(selection.baselineServerEntries == ["claude_docs", "linear", "github"])
        #expect(selection.baselineToolEntries == ["Skill", "WebSearch", "Bash"])
        #expect(selection.servers.map(\.state) == [.on, .off, .off])

        selection.reset()
        #expect(selection.serversToSend == nil && selection.toolsToSend == nil)
        #expect(selection.servers.map(\.state) == [.on, .on, .on])
    }

    @Test func aListingCarriesTheDaemonsChoiceAndMachine() {
        let absent = ClaudeToolListing(
            Rafiki_V1_ListClaudeToolsResponse.with {
                $0.choiceSource = "default"
                $0.machine = "tools-machine"
            })
        #expect(absent.chosenServers == nil && absent.chosenTools == nil)
        #expect(absent.choiceSource == "default" && absent.machine == "tools-machine")
        let empty = ClaudeToolListing(
            Rafiki_V1_ListClaudeToolsResponse.with {
                $0.chosenMcpServers.items = []
                $0.chosenTools.items = ["Skill"]
                $0.choiceSource = "preset"
            })
        #expect(empty.chosenServers == [] && empty.chosenTools == ["Skill"])
        #expect(empty.choiceSource == "preset")
    }

    @Test func theTreeKeepsBothClaudeListsAndWhetherTheyWerePresent() {
        var tree = AgentTree()
        tree.seed([
            .with {
                $0.childID = "c_claude"
                $0.kind = "claude"
                $0.claudeMcpServers.items = ["claude_docs"]
            },
            .with {
                $0.childID = "c_empty"
                $0.kind = "claude"
                $0.claudeMcpServers.items = []
                $0.claudeTools.items = ["Skill"]
            },
            .with {
                $0.childID = "c_bare"
                $0.kind = "fundi"
            },
        ])
        #expect(tree.agent("c_claude")?.claudeMcpServers == ["claude_docs"])
        #expect(tree.agent("c_claude")?.claudeTools == nil)
        #expect(tree.agent("c_empty")?.claudeMcpServers == [])
        #expect(tree.agent("c_empty")?.claudeTools == ["Skill"])
        #expect(tree.agent("c_bare")?.claudeMcpServers == nil)
        #expect(tree.agent("c_bare")?.claudeTools == nil)
    }
}

private func listingResponse() -> Rafiki_V1_ListClaudeToolsResponse {
    Rafiki_V1_ListClaudeToolsResponse.with {
        $0.servers = [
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
            .with {
                $0.name = "github"
                $0.shortName = "github"
                $0.status = "needs-auth"
            },
        ]
        $0.builtins = [
            .with {
                $0.name = "Skill"
                $0.bytes = 400
            },
            .with {
                $0.name = "Bash"
                $0.bytes = 2000
            },
        ]
        $0.listedAt = .init(date: Date(timeIntervalSince1970: 1_800_000_000))
    }
}

@MainActor @Suite struct ClaudeToolStoreTests {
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

    @Test func aListingLoadsIntoItsServersAndBuiltins() async throws {
        let daemon = try await StubServer { request in
            switch request.method {
            case "ListClaudeTools": return try .unary(listingResponse())
            default: return try .error(404, code: "not_found")
            }
        }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let store = ClaudeToolStore(client: client)
        store.load(childID: "c_a")
        #expect(
            await waitUntil {
                if case .loaded = store.state { return true } else { return false }
            })
        guard case .loaded(let listing) = store.state else {
            Issue.record("expected a listing")
            return
        }
        #expect(listing.servers.map(\.name) == ["claude_ai_Linear", "github"])
        #expect(listing.servers[0].tools.map(\.name) == ["list", "create"])
        #expect(listing.builtins.map(\.name) == ["Skill", "Bash"])
        #expect(listing.listedAt == Date(timeIntervalSince1970: 1_800_000_000))
        let asked = try daemon.requests[0].message(Rafiki_V1_ListClaudeToolsRequest.self)
        #expect(asked.childID == "c_a" && !asked.refresh)
    }

    @Test func aRefreshAsksTheMachineAgain() async throws {
        let daemon = try await StubServer { request in
            switch request.method {
            case "ListClaudeTools": return try .unary(listingResponse())
            default: return try .error(404, code: "not_found")
            }
        }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let store = ClaudeToolStore(client: client)
        store.load(childID: "c_a", refresh: true)
        #expect(
            await waitUntil {
                if case .loaded = store.state { return true } else { return false }
            })
        let asked = try daemon.requests[0].message(Rafiki_V1_ListClaudeToolsRequest.self)
        #expect(asked.childID == "c_a" && asked.refresh)
    }

    @Test func unimplementedSaysTheServerCannotListClaudesTools() async throws {
        let daemon = try await StubServer { _ in try .error(404, code: "unimplemented") }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let store = ClaudeToolStore(client: client)
        store.load(childID: "a")
        #expect(
            await waitUntil {
                store.state
                    == .failed("This server cannot list Claude's tools. Update it to choose them.")
            })
    }

    @Test func aFailureShowsTheServersMessage() async throws {
        let daemon = try await StubServer { _ in
            var answer = try StubServer.Answer.error(400, code: "failed_precondition")
            answer.body = try JSONSerialization.data(withJSONObject: [
                "code": "failed_precondition", "message": "this is not a claude agent",
            ])
            return answer
        }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let store = ClaudeToolStore(client: client)
        store.load(childID: "a")
        #expect(await waitUntil { store.state == .failed("this is not a claude agent") })
        #expect(ClaudeToolStore.text(Broken()) == "The pipe is closed.")
        #expect(
            ClaudeToolStore.text(RafikiError(.other(.internalError), message: ""))
                == "Claude's tools did not load.")
    }

    @Test func aSlowFirstLoadDoesNotReplaceTheSecond() async throws {
        let gate = DispatchSemaphore(value: 0)
        let slowSeen = Mutex(false)
        let daemon = try await GatedServer { request in
            let asked = try request.message(Rafiki_V1_ListClaudeToolsRequest.self)
            if asked.childID == "slow" {
                slowSeen.withLock { $0 = true }
                gate.wait()
                return try .unary(
                    Rafiki_V1_ListClaudeToolsResponse.with {
                        $0.builtins = [
                            .with {
                                $0.name = "Slow"
                                $0.bytes = 400
                            }
                        ]
                    })
            }
            return try .unary(listingResponse())
        }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let store = ClaudeToolStore(client: client)

        store.load(childID: "slow")
        #expect(await waitUntil { slowSeen.withLock { $0 } })
        #expect(store.state == .loading)
        store.load(childID: "fast")
        #expect(
            await waitUntil {
                if case .loaded(let listing) = store.state {
                    return listing.builtins.map(\.name) == ["Skill", "Bash"]
                }
                return false
            })

        gate.signal()
        try await Task.sleep(for: .milliseconds(150))
        guard case .loaded(let listing) = store.state else {
            Issue.record("expected the second load to stay")
            return
        }
        #expect(listing.builtins.map(\.name) == ["Skill", "Bash"])
    }

    @Test func aPlannedSpawnListingAsksTheSpawnAndCarriesItsChoice() async throws {
        let daemon = try await StubServer { request in
            switch request.method {
            case "ListClaudeTools":
                return try .unary(
                    Rafiki_V1_ListClaudeToolsResponse.with {
                        $0.servers = [
                            .with {
                                $0.name = "claude_docs"
                                $0.shortName = "claude_docs"
                                $0.status = "connected"
                            }
                        ]
                        $0.chosenMcpServers.items = ["claude_docs"]
                        $0.chosenTools.items = ["Skill"]
                        $0.choiceSource = "preset"
                        $0.machine = "tools-machine"
                    })
            default: return try .error(404, code: "not_found")
            }
        }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let store = ClaudeToolStore(client: client)
        let spawn = Rafiki_V1_SpawnRequest.with {
            $0.cwd = "/work"
            $0.preset = "seat"
            $0.executors = ["e2"]
        }
        store.load(target: .planned(spawn))
        #expect(
            await waitUntil {
                if case .loaded = store.state { return true } else { return false }
            })
        guard case .loaded(let listing) = store.state else {
            Issue.record("expected a listing")
            return
        }
        #expect(listing.chosenServers == ["claude_docs"] && listing.chosenTools == ["Skill"])
        #expect(listing.choiceSource == "preset" && listing.machine == "tools-machine")
        let asked = try daemon.requests[0].message(Rafiki_V1_ListClaudeToolsRequest.self)
        #expect(asked.childID.isEmpty && asked.hasSpawn && !asked.choiceOnly && !asked.refresh)
        #expect(asked.spawn.cwd == "/work" && asked.spawn.preset == "seat")
        #expect(asked.spawn.executors == ["e2"])
    }
}
