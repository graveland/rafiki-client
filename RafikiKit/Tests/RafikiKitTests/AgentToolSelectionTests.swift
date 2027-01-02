import Foundation
import RafikiSDK
import Synchronization
import Testing

@testable import RafikiKit

private func tool(
    _ name: String, detail: String = "", bytes: Int64 = 400
) -> AgentToolListing.Tool {
    AgentToolListing.Tool(name: name, detail: detail, bytes: bytes)
}

private func server(
    _ name: String, listed: Bool = true, error: String = "", tools: [AgentToolListing.Tool] = []
) -> AgentToolListing.Server {
    AgentToolListing.Server(name: name, isListed: listed, error: error, tools: tools)
}

private func skill(_ name: String, detail: String = "") -> AgentToolListing.Skill {
    AgentToolListing.Skill(name: name, detail: detail)
}

private let servers: [AgentToolListing.Server] = [
    server(
        "alpha",
        tools: [tool("get_issue", bytes: 100_000), tool("list_issues", bytes: 100_000)]),
    server("beta", tools: [tool("search", bytes: 4_000)]),
    server("slack", listed: false),
]

private let tools: [AgentToolListing.Tool] = [
    tool("bash", bytes: 4_000), tool("read", bytes: 8_000), tool("write", bytes: 8_000),
]

private let skills: [AgentToolListing.Skill] = [
    skill("probe", detail: "a skill the fixture planted"),
    skill("rafiki:writing-plans", detail: "Use when turning a design into a plan"),
]

private func listing(
    servers chosenServers: [String] = ["all"], tools chosenTools: [String] = ["all"],
    skills chosenSkills: [String] = ["all"]
) -> AgentToolListing {
    AgentToolListing(
        tools: tools, servers: servers, skills: skills,
        chosenTools: chosenTools, chosenServers: chosenServers, chosenSkills: chosenSkills)
}

private func claudeListing(servers chosenServers: [String] = ["all"]) -> AgentToolListing {
    AgentToolListing(
        tools: [], servers: servers, skills: [], chosenTools: ["all"],
        chosenServers: chosenServers, chosenSkills: ["all"])
}

private struct Broken: LocalizedError {
    var errorDescription: String? { "The pipe is closed." }
}

@Suite struct AgentToolSelectionTests {
    @Test func aListingMapsTheDaemonsAnswer() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let response = Rafiki_V1_ListAgentToolsResponse.with {
            $0.tools = [
                .with {
                    $0.name = "bash"
                    $0.description_p = "run a command"
                    $0.bytes = 4_000
                    $0.active = true
                }
            ]
            $0.servers = [
                .with {
                    $0.name = "alpha"
                    $0.listed = true
                    $0.listedAt = .init(date: at)
                    $0.active = true
                    $0.tools = [
                        .with {
                            $0.name = "get_issue"
                            $0.description_p = "fetch an issue"
                            $0.bytes = 100_000
                        }
                    ]
                },
                .with {
                    $0.name = "slack"
                    $0.error = "connect slack: no answer within 10s"
                },
            ]
            $0.skills = [
                .with {
                    $0.name = "probe"
                    $0.description_p = "a skill"
                    $0.active = true
                }
            ]
            $0.chosenMcpServers.items = ["alpha/get_issue"]
            $0.chosenTools.items = ["all"]
            $0.chosenSkills.items = []
        }
        let got = AgentToolListing(response)
        #expect(got.tools.map(\.name) == ["bash"])
        #expect(got.tools[0].detail == "run a command" && got.tools[0].bytes == 4_000)
        #expect(got.tools[0].isActive)
        #expect(got.servers.map(\.name) == ["alpha", "slack"])
        #expect(got.servers[0].isListed && got.servers[0].isActive)
        #expect(got.servers[0].listedAt == at)
        #expect(got.servers[0].tools.map(\.name) == ["get_issue"])
        #expect(got.servers[0].tools[0].detail == "fetch an issue")
        #expect(got.servers[0].tools[0].bytes == 100_000)
        #expect(!got.servers[1].isListed && got.servers[1].error == "connect slack: no answer within 10s")
        #expect(got.skills.map(\.name) == ["probe"])
        #expect(got.skills[0].detail == "a skill" && got.skills[0].isActive)
        #expect(got.chosenServers == ["alpha/get_issue"])
        #expect(got.chosenTools == ["all"])
        #expect(got.chosenSkills == [])

        // A list the daemon did not send is everything, as an unset selection is.
        let bare = AgentToolListing(Rafiki_V1_ListAgentToolsResponse())
        #expect(bare.chosenServers == ["all"] && bare.chosenTools == ["all"])
        #expect(bare.chosenSkills == ["all"])
    }

    @Test func serversShowTheirStateWithCountsAndSizes() {
        let selection = AgentToolSelection(
            listing: listing(servers: ["alpha/get_issue", "beta"], tools: [], skills: []))
        let rows = selection.servers
        #expect(rows.map(\.state) == [.some, .on, .off])
        #expect(rows.map(\.isHere) == [true, true, true])

        let alpha = rows[0]
        #expect(alpha.chosenCount == 1 && alpha.totalCount == 2)
        #expect(alpha.chosenBytes == 100_000 && alpha.totalBytes == 200_000)
        #expect(alpha.countText == "1 of 2 tools" && alpha.sizeText == "~50k")
        #expect(alpha.tools.map(\.isChosen) == [true, false])

        let beta = rows[1]
        #expect(beta.countText == "1 of 1 tool" && beta.sizeText == "~1k")

        let slack = rows[2]
        #expect(!slack.isListed && slack.countText == "" && slack.sizeText == "Size not known")

        #expect(selection.builtinsState == .off && selection.skillsState == .off)
        #expect(selection.chosenBuiltinCount == 0 && selection.builtinCount == 3)
        #expect(selection.chosenBuiltinBytes == 0 && selection.builtinBytes == 20_000)
        #expect(selection.chosenSkillCount == 0 && selection.skillCount == 2)
        #expect(selection.chosenCount == 2 && selection.totalCount == 6)
        #expect(selection.chosenBytes == 104_000 && selection.totalBytes == 224_000)
        #expect(selection.chosenSizeText == "~26k" && selection.totalSizeText == "~56k")
    }

    @Test func absentMeansEverythingAndEmptyMeansNone() {
        let all = AgentToolSelection(listing: listing())
        #expect(all.servers.allSatisfy { $0.state == .on })
        #expect(all.builtinsState == .on && all.skillsState == .on)
        #expect(all.serverEntries == ["all"])
        #expect(all.toolEntries == ["all"])
        #expect(all.skillEntries == ["all"])
        #expect(all.serversToSend == nil && all.toolsToSend == nil && all.skillsToSend == nil)
        #expect(all.chosenCount == 6 && all.chosenBytes == 224_000)
        #expect(all.chosenSizeText == "~56k")

        let none = AgentToolSelection(listing: listing(servers: [], tools: [], skills: []))
        #expect(none.servers.allSatisfy { $0.state == .off })
        #expect(none.builtinsState == .off && none.skillsState == .off)
        #expect(none.serverEntries.isEmpty && none.toolEntries.isEmpty && none.skillEntries.isEmpty)
        #expect(none.serversToSend == nil && none.toolsToSend == nil && none.skillsToSend == nil)
        #expect(none.chosenCount == 0 && none.chosenBytes == 0)
    }

    @Test func entriesAreWholePartialPatternAndNotHere() {
        // A whole server is its name.
        let whole = AgentToolSelection(listing: listing(servers: ["beta"]))
        #expect(whole.serverEntries == ["beta"])
        #expect(whole.servers.map(\.state) == [.off, .on, .off])
        #expect(whole.serversToSend == nil)

        // A partial server is one entry per chosen tool.
        let partial = AgentToolSelection(listing: listing(servers: ["alpha/get_issue"]))
        #expect(partial.serverEntries == ["alpha/get_issue"])
        #expect(partial.servers[0].state == .some)
        #expect(partial.servers[0].tools.map(\.isChosen) == [true, false])
        #expect(partial.serversToSend == nil)

        // A partial entry set covering every tool of its server stays partial: an untouched
        // selection must not widen to the whole server.
        var both = AgentToolSelection(
            listing: listing(servers: ["alpha/get_issue", "alpha/list_issues"]))
        #expect(both.serverEntries == ["alpha/get_issue", "alpha/list_issues"])
        #expect(both.servers[0].state == .some && both.servers[0].chosenCount == 2)
        #expect(both.serversToSend == nil)
        both.switchTool("list_issues", ofServer: "alpha", chosen: false)
        both.switchTool("list_issues", ofServer: "alpha", chosen: true)
        #expect(both.serverEntries == ["alpha"])
        #expect(both.servers[0].state == .on)
        #expect(both.serversToSend == ["alpha"])

        // A stored pattern is shown by what it matches; its section is untouched, so nothing is
        // sent.
        let pattern = AgentToolSelection(listing: listing(servers: ["al*"]))
        #expect(pattern.servers.map(\.state) == [.on, .off, .off])
        #expect(pattern.serverEntries == ["alpha"])
        #expect(pattern.serversToSend == nil)

        // A pattern in a tool half selects exactly the tools it matches.
        let toolPattern = AgentToolSelection(listing: listing(servers: ["alpha/list*"]))
        #expect(toolPattern.servers[0].state == .some)
        #expect(toolPattern.serverEntries == ["alpha/list_issues"])
        #expect(toolPattern.serversToSend == nil)

        // A pattern that matches nothing stays verbatim, marked not here.
        let missed = AgentToolSelection(listing: listing(servers: ["zzz*"]))
        #expect(missed.serverEntries == ["zzz*"])
        let missedRow = missed.servers.last
        #expect(missedRow?.name == "zzz*" && missedRow?.isHere == false)
        #expect(missedRow?.state == .on && missedRow?.countText == "" && missedRow?.sizeText == "")
        #expect(missed.serversToSend == nil)

        // Names the listing does not have stay verbatim, marked not here.
        let missing = AgentToolSelection(
            listing: listing(
                servers: ["ghost", "alpha/nope"], tools: ["NoSuchTool"], skills: ["rafiki:ghost"]))
        #expect(missing.serverEntries == ["ghost", "alpha/nope"])
        #expect(missing.toolEntries == ["NoSuchTool"])
        #expect(missing.skillEntries == ["rafiki:ghost"])
        #expect(missing.serversToSend == nil && missing.toolsToSend == nil)
        #expect(missing.skillsToSend == nil)
        let ghost = missing.servers.first { $0.name == "ghost" }
        #expect(ghost?.isHere == false && ghost?.state == .on && ghost?.tools.isEmpty == true)
        let absentTool = missing.servers.first { $0.name == "alpha/nope" }
        #expect(absentTool?.isHere == false && absentTool?.state == .on)
        let oldTool = missing.builtins.first { $0.name == "NoSuchTool" }
        #expect(oldTool?.isHere == false && oldTool?.isChosen == true)
        let oldSkill = missing.skills.first { $0.name == "rafiki:ghost" }
        #expect(oldSkill?.isHere == false && oldSkill?.isChosen == true)
        #expect(missing.chosenCount == 0 && missing.chosenBytes == 0)
        #expect(missing.servers.dropFirst(3).allSatisfy { !$0.isHere })
    }

    @Test func aKeptNameSurvivesAnotherChange() {
        var selection = AgentToolSelection(
            listing: listing(servers: ["alpha", "ghost"], tools: ["bash", "OldTool"]))
        #expect(selection.serversToSend == nil && selection.toolsToSend == nil)
        selection.switchServer("alpha", chosen: false)
        selection.switchBuiltin("OldTool", chosen: false)
        #expect(selection.serversToSend == ["ghost"])
        #expect(selection.toolsToSend == ["bash"])
        selection.switchServer("ghost", chosen: false)
        #expect(selection.serversToSend != nil && selection.serversToSend?.isEmpty == true)
    }

    @Test func aServerWhoseToolsAreNotKnownCanBeChosenWhole() {
        var selection = AgentToolSelection(listing: listing(servers: [], tools: [], skills: []))
        #expect(selection.servers[2].state == .off)
        #expect(selection.servers[2].sizeText == "Size not known")
        selection.switchServer("slack", chosen: true)
        #expect(selection.servers[2].state == .on)
        #expect(selection.serverEntries == ["slack"])
        #expect(selection.serversToSend == ["slack"])
        selection.switchServer("slack", chosen: false)
        #expect(selection.servers[2].state == .off && selection.serversToSend == nil)

        let failing = AgentToolListing(
            tools: [],
            servers: [server("slack", listed: false, error: "connect slack: no answer within 10s")],
            skills: [], chosenServers: ["slack"])
        let shown = AgentToolSelection(listing: failing)
        #expect(shown.servers[0].isListed == false && shown.servers[0].state == .on)
        #expect(shown.servers[0].error == "connect slack: no answer within 10s")
        #expect(shown.serversToSend == nil)
    }

    @Test func switchingAServerAndOneToolChangesTheEntries() {
        var selection = AgentToolSelection(listing: listing(servers: [], tools: [], skills: []))
        selection.switchServer("beta", chosen: true)
        #expect(selection.servers[1].state == .on && selection.servers[1].chosenCount == 1)
        #expect(selection.serverEntries == ["beta"])

        selection.switchTool("search", ofServer: "beta", chosen: false)
        #expect(selection.servers[1].state == .off && selection.serverEntries.isEmpty)
        selection.switchTool("search", ofServer: "beta", chosen: true)
        #expect(selection.servers[1].state == .on && selection.serverEntries == ["beta"])

        // Unchecking one tool of a whole server leaves the rest as a partial server.
        selection.switchServer("alpha", chosen: true)
        selection.switchTool("get_issue", ofServer: "alpha", chosen: false)
        #expect(selection.servers[0].state == .some)
        #expect(selection.serverEntries == ["alpha/list_issues", "beta"])
        selection.switchServer("alpha", chosen: true)
        #expect(selection.servers[0].state == .on)
        #expect(selection.serverEntries == ["alpha", "beta"])

        // Switching off removes a server's whole and partial choice.
        selection.switchServer("alpha", chosen: false)
        #expect(selection.servers[0].state == .off && selection.serverEntries == ["beta"])
    }

    @Test func choosingNoneFromEverythingSendsAnEmptyList() {
        var servers = AgentToolSelection(listing: listing())
        servers.switchServer("alpha", chosen: false)
        #expect(servers.serverEntries == ["beta", "slack"])
        #expect(servers.serversToSend == ["beta", "slack"])
        servers.switchServer("beta", chosen: false)
        servers.switchServer("slack", chosen: false)
        #expect(servers.serversToSend != nil && servers.serversToSend?.isEmpty == true)

        var builtins = AgentToolSelection(listing: listing())
        builtins.switchBuiltins(false)
        #expect(builtins.builtinsState == .off)
        #expect(builtins.toolsToSend != nil && builtins.toolsToSend?.isEmpty == true)

        var skills = AgentToolSelection(listing: listing())
        skills.switchSkills(false)
        #expect(skills.skillsState == .off)
        #expect(skills.skillsToSend != nil && skills.skillsToSend?.isEmpty == true)
    }

    @Test func switchingBuiltinsAndSkillsChoosesOneOrAll() {
        var selection = AgentToolSelection(listing: listing(tools: ["bash"], skills: ["probe"]))
        #expect(selection.builtinsState == .some && selection.skillsState == .some)
        #expect(selection.builtins.map(\.isChosen) == [true, false, false])
        #expect(selection.skills.map(\.isChosen) == [true, false])
        selection.switchBuiltin("read", chosen: true)
        selection.switchBuiltin("write", chosen: true)
        #expect(selection.builtinsState == .on)
        #expect(selection.toolEntries == ["bash", "read", "write"])
        #expect(selection.toolsToSend == ["bash", "read", "write"])
        selection.switchBuiltin("bash", chosen: false)
        #expect(selection.builtinsState == .some && selection.toolEntries == ["read", "write"])
        selection.switchBuiltins(false)
        #expect(selection.builtinsState == .off && selection.toolEntries.isEmpty)
        #expect(selection.toolsToSend != nil && selection.toolsToSend?.isEmpty == true)
        selection.switchBuiltins(true)
        #expect(selection.builtinsState == .on && selection.toolEntries == ["all"])
        #expect(selection.toolsToSend == ["all"])
        selection.switchSkill("rafiki:writing-plans", chosen: true)
        #expect(selection.skillsState == .on)
        #expect(selection.skillsToSend == ["probe", "rafiki:writing-plans"])
        selection.switchSkill("probe", chosen: false)
        #expect(selection.skillsState == .some && selection.skillEntries == ["rafiki:writing-plans"])
        selection.switchSkills(false)
        #expect(selection.skillsState == .off && selection.skillEntries.isEmpty)
        #expect(selection.skillsToSend != nil && selection.skillsToSend?.isEmpty == true)

        // Unchecking one built-in of the everything state leaves the rest chosen.
        var all = AgentToolSelection(listing: listing())
        all.switchBuiltin("read", chosen: false)
        #expect(all.builtinsState == .some)
        #expect(all.toolEntries == ["bash", "write"])
        #expect(all.toolsToSend == ["bash", "write"])
    }

    @Test func untickingAGroupUnticksTheStoredNamesTheListingLacks() {
        var builtins = AgentToolSelection(
            listing: listing(tools: ["bash", "OldTool"], skills: ["all"]))
        #expect(builtins.toolEntries == ["bash", "OldTool"])
        #expect(builtins.toolsToSend == nil)
        #expect(builtins.builtins.first { $0.name == "OldTool" }?.isHere == false)
        builtins.switchBuiltins(false)
        #expect(builtins.builtinsState == .off)
        #expect(builtins.toolEntries.isEmpty)
        #expect(builtins.toolsToSend != nil && builtins.toolsToSend?.isEmpty == true)
        let oldTool = builtins.builtins.first { $0.name == "OldTool" }
        #expect(oldTool?.isHere == false && oldTool?.isChosen == false)

        var skills = AgentToolSelection(
            listing: listing(tools: ["all"], skills: ["probe", "rafiki:ghost"]))
        #expect(skills.skillEntries == ["probe", "rafiki:ghost"])
        #expect(skills.skillsToSend == nil)
        #expect(skills.skills.first { $0.name == "rafiki:ghost" }?.isHere == false)
        skills.switchSkills(false)
        #expect(skills.skillsState == .off)
        #expect(skills.skillEntries.isEmpty)
        #expect(skills.skillsToSend != nil && skills.skillsToSend?.isEmpty == true)
        let ghost = skills.skills.first { $0.name == "rafiki:ghost" }
        #expect(ghost?.isHere == false && ghost?.isChosen == false)
    }

    @Test func eachSectionAloneSendsOnlyItsOwnList() {
        var serverChoice = AgentToolSelection(
            listing: listing(servers: ["alpha"], tools: ["bash"], skills: ["probe"]))
        serverChoice.switchServer("beta", chosen: true)
        #expect(serverChoice.serversToSend == ["alpha", "beta"])
        #expect(serverChoice.toolsToSend == nil && serverChoice.skillsToSend == nil)

        var builtinChoice = AgentToolSelection(
            listing: listing(servers: ["alpha"], tools: ["bash"], skills: ["probe"]))
        builtinChoice.switchBuiltin("read", chosen: true)
        #expect(builtinChoice.toolsToSend == ["bash", "read"])
        #expect(builtinChoice.serversToSend == nil && builtinChoice.skillsToSend == nil)

        var skillChoice = AgentToolSelection(
            listing: listing(servers: ["alpha"], tools: ["bash"], skills: ["probe"]))
        skillChoice.switchSkill("rafiki:writing-plans", chosen: true)
        #expect(skillChoice.skillsToSend == ["probe", "rafiki:writing-plans"])
        #expect(skillChoice.serversToSend == nil && skillChoice.toolsToSend == nil)
    }

    @Test func filteringMatchesServersToolsBuiltinsAndSkillsByName() {
        let selection = AgentToolSelection(listing: listing())
        let alpha = selection.filtered("AL")
        #expect(alpha.servers.map(\.name) == ["alpha"])
        #expect(alpha.servers[0].tools.map(\.name) == ["get_issue", "list_issues"])
        #expect(alpha.builtins.isEmpty && alpha.skills.isEmpty)

        let issue = selection.filtered("issue")
        #expect(issue.servers.map(\.name) == ["alpha"])
        #expect(issue.servers[0].tools.map(\.name) == ["get_issue", "list_issues"])
        #expect(issue.servers[0].chosenCount == 2 && issue.servers[0].totalCount == 2)

        let read = selection.filtered("read")
        #expect(read.servers.isEmpty && read.builtins.map(\.name) == ["read"])
        #expect(read.skills.isEmpty)

        let plan = selection.filtered("plan")
        #expect(plan.servers.isEmpty && plan.builtins.isEmpty)
        #expect(plan.skills.map(\.name) == ["rafiki:writing-plans"])

        let all = selection.filtered("  ")
        #expect(all.servers.count == 3 && all.builtins.count == 3 && all.skills.count == 2)

        let missing = AgentToolSelection(listing: listing(servers: ["ghost"]))
        #expect(missing.filtered("gho").servers.map(\.name) == ["ghost"])
    }

    @Test func summariesNameWhatIsStored() {
        #expect(AgentToolSelection.summary(servers: nil, tools: nil, skills: nil) == "all")
        #expect(
            AgentToolSelection.summary(servers: ["all"], tools: ["all"], skills: ["all"]) == "all")
        #expect(AgentToolSelection.summary(servers: [], tools: [], skills: []) == "none")
        #expect(
            AgentToolSelection.summary(servers: ["alpha", "beta"], tools: ["all"], skills: ["all"])
                == "alpha, beta")
        #expect(
            AgentToolSelection.summary(
                servers: ["alpha", "beta/get_issue"], tools: ["bash", "read"], skills: ["probe"])
                == "alpha, beta (1 tool); built-in bash, read; skills probe")
        #expect(
            AgentToolSelection.summary(servers: [], tools: nil, skills: nil) == "no servers")
        #expect(
            AgentToolSelection.summary(servers: nil, tools: [], skills: [])
                == "no built-in tools; no skills")
        #expect(
            AgentToolSelection.summary(servers: ["alpha"], tools: nil, skills: nil, kind: .claude)
                == "alpha")
        #expect(
            AgentToolSelection.summary(servers: [], tools: [], skills: ["probe"], kind: .claude)
                == "none")

        var selection = AgentToolSelection(listing: listing(servers: ["alpha"], tools: ["bash"]))
        #expect(selection.summary == "alpha; built-in bash")
        selection.switchServer("beta", chosen: true)
        #expect(selection.summary == "alpha; built-in bash")
        selection.markSaved()
        #expect(selection.summary == "alpha, beta; built-in bash")
    }

    @Test func aNewListingKeepsTheChoiceAndWhatTheAgentHolds() {
        let grown = AgentToolListing(
            tools: tools + [tool("grep", bytes: 4_000)],
            servers: servers + [server("fresh", tools: [tool("one", bytes: 1_000)])],
            skills: skills + [skill("new-skill")])

        // Nothing changed: an untouched everything section still chooses everything the new
        // listing has.
        var all = AgentToolSelection(listing: listing())
        all.updateListing(grown)
        #expect(all.servers.map(\.name) == ["alpha", "beta", "slack", "fresh"])
        #expect(all.servers.allSatisfy { $0.state == .on } == true)
        #expect(all.builtins.map(\.name) == ["bash", "read", "write", "grep"])
        #expect(all.builtinsState == .on && all.skillsState == .on)
        #expect(all.serversToSend == nil && all.toolsToSend == nil && all.skillsToSend == nil)

        // An edited section keeps its exact choice; what the new listing adds is off.
        var edited = AgentToolSelection(listing: listing())
        edited.switchServer("alpha", chosen: false)
        edited.switchSkill("probe", chosen: false)
        edited.updateListing(grown)
        #expect(edited.servers.first { $0.name == "alpha" }?.state == .off)
        #expect(edited.servers.first { $0.name == "fresh" }?.state == .off)
        #expect(edited.serversToSend == ["beta", "slack"])
        #expect(edited.skillsToSend == ["rafiki:writing-plans"])
        #expect(edited.toolsToSend == nil)

        // Choosing none stays none, including what the new listing added.
        var none = AgentToolSelection(listing: listing())
        for name in ["alpha", "beta", "slack"] { none.switchServer(name, chosen: false) }
        none.switchBuiltins(false)
        none.switchSkills(false)
        none.updateListing(grown)
        #expect(none.serversToSend != nil && none.serversToSend?.isEmpty == true)
        #expect(none.toolsToSend != nil && none.toolsToSend?.isEmpty == true)
        #expect(none.skillsToSend != nil && none.skillsToSend?.isEmpty == true)

        // A stored name the listing lacks survives another listing that still names it.
        let grownKept = AgentToolListing(
            tools: tools + [tool("grep", bytes: 4_000)],
            servers: servers + [server("fresh", tools: [tool("one", bytes: 1_000)])],
            skills: skills + [skill("new-skill")],
            chosenTools: ["OldTool"], chosenServers: ["gone"], chosenSkills: ["all"])
        var kept = AgentToolSelection(listing: listing(servers: ["gone"], tools: ["OldTool"]))
        kept.updateListing(grownKept)
        #expect(kept.servers.first { $0.name == "gone" }?.isHere == false)
        #expect(kept.builtins.first { $0.name == "OldTool" }?.isHere == false)
        #expect(kept.serversToSend == nil && kept.toolsToSend == nil)
    }

    @Test func anUntouchedSectionTakesTheNewListingsLists() {
        let grown = AgentToolListing(
            tools: tools,
            servers: servers + [server("alpine", tools: [tool("ping", bytes: 4_000)])],
            skills: skills,
            chosenTools: ["all"], chosenServers: ["al*"], chosenSkills: ["all"])
        var pattern = AgentToolSelection(listing: listing(servers: ["al*"]))
        #expect(pattern.serverEntries == ["alpha"])
        pattern.updateListing(grown)
        #expect(pattern.serverEntries == ["alpha", "alpine"])
        #expect(pattern.servers.first { $0.name == "alpine" }?.state == .on)
        #expect(pattern.serversToSend == nil)

        var untouched = AgentToolSelection(listing: listing(servers: ["alpha"]))
        untouched.updateListing(
            AgentToolListing(
                tools: tools, servers: servers, skills: skills,
                chosenTools: ["all"], chosenServers: ["alpha", "beta"], chosenSkills: ["all"]))
        #expect(untouched.serverEntries == ["alpha", "beta"])
        #expect(untouched.serversToSend == nil)
    }

    @Test func anEditMadeBeforeARefreshSurvivesIt() {
        let grown = AgentToolListing(
            tools: tools, servers: servers, skills: skills,
            chosenTools: ["all"], chosenServers: ["alpha"], chosenSkills: ["all"])
        var selection = AgentToolSelection(listing: listing(servers: ["alpha"]))
        selection.switchServer("beta", chosen: true)
        #expect(selection.serversToSend == ["alpha", "beta"])
        selection.updateListing(grown)
        #expect(selection.serverEntries == ["alpha", "beta"])
        #expect(selection.serversToSend == ["alpha", "beta"])
        // A discard goes back to what the agent holds, the new listing's own list.
        selection.reset()
        #expect(selection.serverEntries == ["alpha"])
        #expect(selection.serversToSend == nil)
    }

    @Test func anUntouchedPartialServerIsNotWidened() {
        var selection = AgentToolSelection(
            listing: listing(
                servers: ["alpha/get_issue", "alpha/list_issues", "beta"],
                tools: ["all"], skills: ["all"]))
        selection.switchSkill("probe", chosen: false)
        #expect(selection.serversToSend == nil)
        selection.switchServer("slack", chosen: true)
        let servers = [
            "alpha/get_issue", "alpha/list_issues", "beta", "slack",
        ]
        #expect(selection.serverEntries == servers)
        #expect(selection.serversToSend == servers)
        #expect(selection.skillsToSend == ["rafiki:writing-plans"])
        #expect(selection.toolsToSend == nil)
    }

    @Test func aBoxToggledWhileASaveIsInFlightStaysUnsaved() {
        var selection = AgentToolSelection(listing: listing())
        selection.switchSkills(false)
        let sentSkills = selection.skillsToSend
        #expect(sentSkills?.isEmpty == true)
        // The operator unchecks another box while the request is in flight.
        selection.switchBuiltin("bash", chosen: false)
        selection.markSaved(servers: nil, tools: nil, skills: sentSkills)
        #expect(selection.skillsToSend == nil)
        #expect(selection.toolsToSend == ["read", "write"])
        #expect(selection.builtins.first { $0.name == "bash" }?.isChosen == false)
        // What the agent holds is the list that was sent.
        selection.reset()
        #expect(selection.skillsToSend == nil && selection.toolsToSend == nil)
        #expect(selection.builtins.first { $0.name == "bash" }?.isChosen == true)
        #expect(selection.skillsState == .off)
    }

    @Test func aDiscardedChoiceGoesBackToWhatTheAgentHolds() {
        var selection = AgentToolSelection(
            listing: listing(servers: ["alpha"], tools: ["bash"], skills: ["probe"]))
        selection.switchServer("beta", chosen: true)
        selection.switchBuiltin("read", chosen: true)
        selection.switchSkill("rafiki:writing-plans", chosen: true)
        #expect(selection.serversToSend == ["alpha", "beta"])
        #expect(selection.toolsToSend == ["bash", "read"])
        #expect(selection.skillsToSend == ["probe", "rafiki:writing-plans"])
        selection.reset()
        #expect(selection.serversToSend == nil && selection.toolsToSend == nil)
        #expect(selection.skillsToSend == nil)
        #expect(selection.servers.first { $0.name == "beta" }?.state == .off)
        #expect(selection.builtins.first { $0.name == "read" }?.isChosen == false)
        #expect(selection.skills.first { $0.name == "rafiki:writing-plans" }?.isChosen == false)
        // A newer listing after a reset keeps the held choice.
        selection.updateListing(
            listing(servers: ["alpha"], tools: ["bash"], skills: ["probe"]))
        #expect(selection.serversToSend == nil && selection.toolsToSend == nil)
        #expect(selection.skillsToSend == nil)
    }

    @Test func changingBackToWhatWasStoredSendsNothing() {
        var selection = AgentToolSelection(listing: listing(servers: [], tools: [], skills: []))
        selection.switchServer("alpha", chosen: true)
        #expect(selection.serversToSend == ["alpha"])
        selection.switchServer("alpha", chosen: false)
        #expect(selection.serversToSend == nil)

        var all = AgentToolSelection(listing: listing())
        all.switchServer("alpha", chosen: false)
        #expect(all.serversToSend == ["beta", "slack"])
        all.switchServer("alpha", chosen: true)
        #expect(all.serverEntries == ["all"])
        #expect(all.serversToSend == nil)

        all.switchBuiltin("read", chosen: false)
        #expect(all.toolsToSend == ["bash", "write"])
        all.switchBuiltin("read", chosen: true)
        #expect(all.toolEntries == ["all"])
        #expect(all.toolsToSend == nil)
    }

    @Test func aClaudeAgentChoosesItsRafikiServersAlone() {
        let listing = claudeListing()
        let selection = AgentToolSelection(listing: listing, kind: .claude)
        #expect(selection.builtins.isEmpty && selection.skills.isEmpty)
        #expect(selection.builtinsState == .off && selection.skillsState == .off)
        #expect(selection.builtinCount == 0 && selection.skillCount == 0)
        #expect(selection.chosenBuiltinCount == 0 && selection.chosenSkillCount == 0)
        #expect(selection.chosenCount == 3 && selection.totalCount == 3)
        #expect(selection.toolEntries == ["all"] && selection.skillEntries == ["all"])
        #expect(selection.summary == "all")

        var chosen = AgentToolSelection(listing: listing, kind: .claude)
        chosen.switchServer("alpha", chosen: false)
        #expect(chosen.serversToSend == ["beta", "slack"])
        #expect(chosen.toolsToSend == nil && chosen.skillsToSend == nil)
        #expect(chosen.summary == "all")

        var nilTools = AgentToolSelection(listing: claudeListing(servers: ["alpha"]), kind: .claude)
        #expect(nilTools.summary == "alpha")
        nilTools.switchServer("beta", chosen: true)
        #expect(nilTools.serversToSend == ["alpha", "beta"])
        #expect(nilTools.toolsToSend == nil && nilTools.skillsToSend == nil)
        nilTools.switchBuiltin("bash", chosen: false)
        nilTools.switchBuiltins(false)
        nilTools.switchSkill("probe", chosen: false)
        nilTools.switchSkills(false)
        #expect(nilTools.toolEntries == ["all"] && nilTools.skillEntries == ["all"])
        #expect(nilTools.toolsToSend == nil && nilTools.skillsToSend == nil)

        let grown = AgentToolListing(
            tools: [], servers: servers + [server("fresh", tools: [tool("one")])], skills: [],
            chosenTools: ["all"], chosenServers: ["alpha"], chosenSkills: ["all"])
        nilTools.updateListing(grown)
        #expect(nilTools.serversToSend == ["alpha", "beta"])
        #expect(nilTools.toolsToSend == nil && nilTools.skillsToSend == nil)
        #expect(nilTools.servers.map(\.name) == ["alpha", "beta", "slack", "fresh"])
        nilTools.reset()
        #expect(nilTools.serversToSend == nil)
        #expect(nilTools.servers.first { $0.name == "beta" }?.state == .off)
    }

    @Test func aPatternMatchesLikeTheDaemons() {
        #expect(AgentPattern.matches("all", "anything"))
        #expect(AgentPattern.matches("al*", "alpha"))
        #expect(AgentPattern.matches("alpha/list*", "alpha/list_issues"))
        #expect(!AgentPattern.matches("al*", "beta"))
        #expect(AgentPattern.matches("alph?", "alpha"))
        #expect(!AgentPattern.matches("alph?", "alphaa"))
        #expect(AgentPattern.matches("*", ""))
        #expect(!AgentPattern.matches("", "alpha"))
    }

    @Test func aWholeEntryIsTriedBeforeAToolEntry() {
        let slashed = AgentToolListing(
            tools: [],
            servers: [
                server("alpha/get", tools: [tool("issue")]),
                server("alpha", tools: [tool("get")]),
            ],
            skills: [], chosenServers: ["alpha/get"])
        let selection = AgentToolSelection(listing: slashed)
        #expect(selection.servers.map(\.state) == [.on, .off])
        #expect(selection.serverEntries == ["alpha/get"])
        #expect(selection.serversToSend == nil)
    }
}

private func listingResponse() -> Rafiki_V1_ListAgentToolsResponse {
    Rafiki_V1_ListAgentToolsResponse.with {
        $0.tools = [
            .with {
                $0.name = "bash"
                $0.bytes = 4_000
            },
            .with {
                $0.name = "read"
                $0.bytes = 8_000
            },
        ]
        $0.servers = [
            .with {
                $0.name = "alpha"
                $0.listed = true
                $0.listedAt = .init(date: Date(timeIntervalSince1970: 1_800_000_000))
                $0.tools = [
                    .with {
                        $0.name = "get_issue"
                        $0.bytes = 100_000
                    }
                ]
            },
            .with { $0.name = "slack" },
        ]
        $0.skills = [
            .with {
                $0.name = "probe"
                $0.description_p = "a skill the fixture planted"
            }
        ]
        $0.chosenMcpServers.items = ["alpha"]
        $0.chosenTools.items = ["all"]
        $0.chosenSkills.items = ["all"]
    }
}

@MainActor @Suite struct AgentToolStoreTests {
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

    @Test func aListingLoadsIntoItsToolsServersAndSkills() async throws {
        let daemon = try await StubServer { request in
            switch request.method {
            case "ListAgentTools": return try .unary(listingResponse())
            default: return try .error(404, code: "not_found")
            }
        }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let store = AgentToolStore(client: client)
        store.load(childID: "c_a")
        #expect(
            await waitUntil {
                if case .loaded = store.state { return true } else { return false }
            })
        guard case .loaded(let listing) = store.state else {
            Issue.record("expected a listing")
            return
        }
        #expect(listing.tools.map(\.name) == ["bash", "read"])
        #expect(listing.servers.map(\.name) == ["alpha", "slack"])
        #expect(listing.servers[0].tools.map(\.name) == ["get_issue"])
        #expect(listing.servers[0].listedAt == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(!listing.servers[1].isListed)
        #expect(listing.skills.map(\.name) == ["probe"])
        #expect(listing.chosenServers == ["alpha"])
        let asked = try daemon.requests[0].message(Rafiki_V1_ListAgentToolsRequest.self)
        #expect(asked.childID == "c_a" && !asked.refresh)
    }

    @Test func aRefreshConnectsToTheServersAgain() async throws {
        let daemon = try await StubServer { request in
            switch request.method {
            case "ListAgentTools": return try .unary(listingResponse())
            default: return try .error(404, code: "not_found")
            }
        }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let store = AgentToolStore(client: client)
        store.load(childID: "c_a", refresh: true)
        #expect(
            await waitUntil {
                if case .loaded = store.state { return true } else { return false }
            })
        let asked = try daemon.requests[0].message(Rafiki_V1_ListAgentToolsRequest.self)
        #expect(asked.childID == "c_a" && asked.refresh)
    }

    @Test func unimplementedSaysTheServerCannotListAnAgentsTools() async throws {
        let daemon = try await StubServer { _ in try .error(404, code: "unimplemented") }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let store = AgentToolStore(client: client)
        store.load(childID: "a")
        #expect(
            await waitUntil {
                store.state
                    == .failed("This server cannot list an agent's tools. Update it to change them.")
            })
    }

    @Test func aFailureShowsTheServersMessage() async throws {
        let daemon = try await StubServer { _ in
            var answer = try StubServer.Answer.error(400, code: "invalid_argument")
            answer.body = try JSONSerialization.data(withJSONObject: [
                "code": "invalid_argument",
                "message": "child c_a is a script agent; only a fundi or claude agent has tools to list",
            ])
            return answer
        }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let store = AgentToolStore(client: client)
        store.load(childID: "c_a")
        #expect(
            await waitUntil {
                store.state
                    == .failed(
                        "child c_a is a script agent; only a fundi or claude agent has tools to list"
                    )
            })
        #expect(AgentToolStore.text(Broken()) == "The pipe is closed.")
        #expect(
            AgentToolStore.text(RafikiError(.other(.internalError), message: ""))
                == "The agent's tools did not load.")
    }

    @Test func aSlowFirstLoadDoesNotReplaceTheSecond() async throws {
        let gate = DispatchSemaphore(value: 0)
        let slowSeen = Mutex(false)
        let daemon = try await GatedServer { request in
            let asked = try request.message(Rafiki_V1_ListAgentToolsRequest.self)
            if asked.childID == "slow" {
                slowSeen.withLock { $0 = true }
                gate.wait()
                return try .unary(
                    Rafiki_V1_ListAgentToolsResponse.with {
                        $0.tools = [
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
        let store = AgentToolStore(client: client)

        store.load(childID: "slow")
        #expect(await waitUntil { slowSeen.withLock { $0 } })
        #expect(store.state == .loading)
        store.load(childID: "fast")
        #expect(
            await waitUntil {
                if case .loaded(let listing) = store.state {
                    return listing.tools.map(\.name) == ["bash", "read"]
                }
                return false
            })

        gate.signal()
        try await Task.sleep(for: .milliseconds(150))
        guard case .loaded(let listing) = store.state else {
            Issue.record("expected the second load to stay")
            return
        }
        #expect(listing.tools.map(\.name) == ["bash", "read"])
    }
}
