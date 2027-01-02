import Foundation
import Observation
import RafikiSDK

/// What a fundi or claude agent's tools could be: every built-in tool it may have, its MCP
/// servers with their tools, and the skills it may have, as one listing answers.
public struct AgentToolListing: Equatable, Sendable {
    public struct Tool: Identifiable, Equatable, Sendable {
        public let name: String
        /// The description the daemon holds for the tool.
        public let detail: String
        /// The length of the compact definition JSON in bytes.
        public let bytes: Int64
        public let isActive: Bool

        public init(name: String, detail: String = "", bytes: Int64 = 0, isActive: Bool = false) {
            self.name = name
            self.detail = detail
            self.bytes = bytes
            self.isActive = isActive
        }

        public var id: String { name }
    }

    public struct Server: Identifiable, Equatable, Sendable {
        public let name: String
        /// False when the server's tools are not known: nothing is saved and no refresh reached it.
        public let isListed: Bool
        /// Why a refresh could not list the server, empty when none said.
        public let error: String
        /// When the server's tools were listed, or nil when not known.
        public let listedAt: Date?
        public let tools: [Tool]
        public let isActive: Bool

        public init(
            name: String, isListed: Bool = true, error: String = "", listedAt: Date? = nil,
            tools: [Tool] = [], isActive: Bool = false
        ) {
            self.name = name
            self.isListed = isListed
            self.error = error
            self.listedAt = listedAt
            self.tools = tools
            self.isActive = isActive
        }

        public var id: String { name }
    }

    public struct Skill: Identifiable, Equatable, Sendable {
        public let name: String
        public let detail: String
        public let isActive: Bool

        public init(name: String, detail: String = "", isActive: Bool = false) {
            self.name = name
            self.detail = detail
            self.isActive = isActive
        }

        public var id: String { name }
    }

    /// The built-in tools the agent could have, in the order the daemon lists them.
    public let tools: [Tool]
    public let servers: [Server]
    public let skills: [Skill]
    /// The lists the agent holds now: `all` is everything, empty is none, and any other list
    /// names the entries. A list the daemon leaves out reads as `all`.
    public let chosenTools: [String]
    public let chosenServers: [String]
    public let chosenSkills: [String]

    public init(
        tools: [Tool] = [], servers: [Server] = [], skills: [Skill] = [],
        chosenTools: [String] = ["all"], chosenServers: [String] = ["all"],
        chosenSkills: [String] = ["all"]
    ) {
        self.tools = tools
        self.servers = servers
        self.skills = skills
        self.chosenTools = chosenTools
        self.chosenServers = chosenServers
        self.chosenSkills = chosenSkills
    }

    public init(_ response: Rafiki_V1_ListAgentToolsResponse) {
        tools = response.tools.map {
            Tool(name: $0.name, detail: $0.description_p, bytes: $0.bytes, isActive: $0.active)
        }
        servers = response.servers.map { server in
            Server(
                name: server.name, isListed: server.listed, error: server.error,
                listedAt: server.hasListedAt ? server.listedAt.date : nil,
                tools: server.tools.map {
                    Tool(
                        name: $0.name, detail: $0.description_p, bytes: $0.bytes,
                        isActive: $0.active)
                },
                isActive: server.active)
        }
        skills = response.skills.map {
            Skill(name: $0.name, detail: $0.description_p, isActive: $0.active)
        }
        chosenTools = response.hasChosenTools ? response.chosenTools.items : ["all"]
        chosenServers = response.hasChosenMcpServers ? response.chosenMcpServers.items : ["all"]
        chosenSkills = response.hasChosenSkills ? response.chosenSkills.items : ["all"]
    }
}

/// One fundi or claude agent's choice of its rafiki tools, MCP servers and skills, edited
/// against a listing of what it could have.
///
/// The stored lists are tri-state: absent or the single entry `all` means everything, an empty
/// list means none, and any other list names the entries. An MCP server entry is a server
/// pattern, such as `lin*`, or `<server>/<tool>` for one tool of it. The listing's chosen lists
/// are the baseline, so opening the checklist changes nothing and a section the operator did not
/// touch is never sent. The three lists to send come from the choice: nil for one that did not
/// change.
public struct AgentToolSelection: Equatable, Sendable {
    /// What a row's checkbox shows: every entry chosen, none, or only some.
    public typealias State = ToolChoiceState

    /// The kind decides the sections: a fundi agent chooses its built-in tools and skills too,
    /// a claude agent chooses only its rafiki MCP servers.
    public enum Kind: Equatable, Sendable {
        case fundi, claude
    }

    /// One built-in tool, as the checklist draws it. A stored name the listing does not have is
    /// drawn too, marked.
    public struct Tool: Identifiable, Equatable, Sendable {
        public let name: String
        public let detail: String
        public let bytes: Int64
        public let isChosen: Bool
        /// False for a stored name the listing does not have.
        public let isHere: Bool

        public var id: String { name }

        /// The size as an estimated token count.
        public var sizeText: String { AgentToolSelection.sizeText(bytes) }
    }

    public struct Skill: Identifiable, Equatable, Sendable {
        public let name: String
        public let detail: String
        public let isChosen: Bool
        /// False for a stored name the listing does not have.
        public let isHere: Bool

        public var id: String { name }
    }

    /// One MCP server as the checklist draws it, or a stored entry the listing does not have.
    public struct Server: Identifiable, Equatable, Sendable {
        public let name: String
        /// False when the server's tools are not known: nothing is saved and no refresh reached
        /// it. A stored entry the listing does not have is not listed either.
        public let isListed: Bool
        /// Why a refresh could not list the server, empty when none said.
        public let error: String
        /// When the server's tools were listed, or nil when not known.
        public let listedAt: Date?
        public let tools: [Tool]
        public let state: State
        /// The listed tools of the server that are chosen.
        public let chosenCount: Int
        public let totalCount: Int
        public let chosenBytes: Int64
        public let totalBytes: Int64
        /// False for a stored entry the listing does not have.
        public let isHere: Bool

        public var id: String { name }

        /// The count the row shows, such as "2 of 2 tools", or empty when the tools are not known.
        public var countText: String {
            guard isListed else { return "" }
            return "\(chosenCount) of \(totalCount) tool\(totalCount == 1 ? "" : "s")"
        }

        /// The server's listed size as an estimated token count, "Size not known" when its tools
        /// are not known, or empty for a stored entry the listing does not have.
        public var sizeText: String {
            guard isListed else { return isHere ? "Size not known" : "" }
            return AgentToolSelection.sizeText(totalBytes)
        }
    }

    /// The rows a search leaves.
    public struct Matches: Equatable, Sendable {
        public let servers: [Server]
        public let builtins: [Tool]
        public let skills: [Skill]
    }

    private struct Missing: Equatable {
        let name: String
        var isChosen: Bool
    }

    private struct Entries: Equatable {
        var servers: [String]
        var tools: [String]
        var skills: [String]
    }

    /// The sections' working choice. Each section's `all` flag is the untouched everything
    /// state; once anything is switched that flag is false and the maps hold the exact choice.
    private struct Choice: Equatable {
        var serversAll = false
        var toolsAll = false
        var skillsAll = false
        /// Chosen whole servers by name. A whole server ignores its tool map.
        var wholeServers: Set<String> = []
        /// Chosen tools of a partial server, by server name.
        var serverTools: [String: Set<String>] = [:]
        var builtins: Set<String> = []
        var skills: Set<String> = []
        /// Stored entries the listing does not have, verbatim, so a save never drops a name the
        /// operator chose earlier. A pattern resolves to what it matches, so it only lands here
        /// when it matches nothing.
        var missingServers: [Missing] = []
        var missingTools: [Missing] = []
        var missingSkills: [Missing] = []

        func serverState(_ server: AgentToolListing.Server) -> ToolChoiceState {
            if serversAll || wholeServers.contains(server.name) { return .on }
            guard let tools = serverTools[server.name], !tools.isEmpty else { return .off }
            return .some
        }

        func toolChosen(_ server: AgentToolListing.Server, _ name: String) -> Bool {
            if serversAll || wholeServers.contains(server.name) { return true }
            return serverTools[server.name]?.contains(name) ?? false
        }

        func builtinChosen(_ name: String) -> Bool { toolsAll || builtins.contains(name) }
        func skillChosen(_ name: String) -> Bool { skillsAll || skills.contains(name) }

        mutating func applyServers(_ entries: [String], listing: AgentToolListing) {
            if entries == ["all"] {
                serversAll = true
                return
            }
            serversAll = false
            for entry in entries where !entry.isEmpty {
                var matched = false
                // The whole entry is tried first, so a server whose name holds a slash is named
                // before an entry naming one of its tools.
                for server in listing.servers where AgentPattern.matches(entry, server.name) {
                    wholeServers.insert(server.name)
                    matched = true
                }
                if matched { continue }
                if let parts = Self.partial(entry) {
                    for server in listing.servers
                    where AgentPattern.matches(parts.server, server.name) {
                        for tool in server.tools where AgentPattern.matches(parts.tool, tool.name) {
                            if !wholeServers.contains(server.name) {
                                serverTools[server.name, default: []].insert(tool.name)
                            }
                            matched = true
                        }
                    }
                }
                if !matched { missingServers.append(Missing(name: entry, isChosen: true)) }
            }
        }

        mutating func applyTools(_ entries: [String], listing: AgentToolListing) {
            if entries == ["all"] {
                toolsAll = true
                return
            }
            toolsAll = false
            let known = Set(listing.tools.map(\.name))
            for entry in entries where !entry.isEmpty {
                if known.contains(entry) {
                    builtins.insert(entry)
                } else {
                    missingTools.append(Missing(name: entry, isChosen: true))
                }
            }
        }

        mutating func applySkills(_ entries: [String], listing: AgentToolListing) {
            if entries == ["all"] {
                skillsAll = true
                return
            }
            skillsAll = false
            let known = Set(listing.skills.map(\.name))
            for entry in entries where !entry.isEmpty {
                if known.contains(entry) {
                    skills.insert(entry)
                } else {
                    missingSkills.append(Missing(name: entry, isChosen: true))
                }
            }
        }

        /// Turns the untouched everything state into explicit whole-server choices so one server
        /// can then be switched off.
        mutating func materializeServers(_ listing: AgentToolListing) {
            guard serversAll else { return }
            serversAll = false
            for server in listing.servers { wholeServers.insert(server.name) }
        }

        /// Whether the choice covers every listed server whole and nothing else.
        func coversEveryServer(listing: AgentToolListing) -> Bool {
            guard !missingServers.contains(where: \.isChosen) else { return false }
            guard serverTools.values.allSatisfy(\.isEmpty) else { return false }
            return listing.servers.allSatisfy { wholeServers.contains($0.name) }
        }

        /// Whether the choice covers every listed built-in tool and nothing else.
        func coversEveryBuiltin(listing: AgentToolListing) -> Bool {
            guard !missingTools.contains(where: \.isChosen) else { return false }
            return listing.tools.allSatisfy { builtinChosen($0.name) }
        }

        /// Whether the choice covers every listed skill and nothing else.
        func coversEverySkill(listing: AgentToolListing) -> Bool {
            guard !missingSkills.contains(where: \.isChosen) else { return false }
            return listing.skills.allSatisfy { skillChosen($0.name) }
        }

        mutating func materializeTools(_ listing: AgentToolListing) {
            guard toolsAll else { return }
            toolsAll = false
            for tool in listing.tools { builtins.insert(tool.name) }
        }

        mutating func materializeSkills(_ listing: AgentToolListing) {
            guard skillsAll else { return }
            skillsAll = false
            for skill in listing.skills { skills.insert(skill.name) }
        }

        /// The mcp_servers value the choice means: `all` only while the untouched everything
        /// state still stands, otherwise the exact entries in listing order followed by the
        /// stored entries the listing does not have.
        func serverEntries(listing: AgentToolListing) -> [String] {
            if serversAll { return ["all"] }
            var out: [String] = []
            var seen: Set<String> = []
            func add(_ entry: String) {
                if seen.insert(entry).inserted { out.append(entry) }
            }
            for server in listing.servers {
                switch serverState(server) {
                case .on:
                    add(server.name)
                case .some:
                    let selected = serverTools[server.name] ?? []
                    for tool in server.tools where selected.contains(tool.name) {
                        add("\(server.name)/\(tool.name)")
                    }
                case .off:
                    break
                }
            }
            for missing in missingServers where missing.isChosen { add(missing.name) }
            return out
        }

        func toolEntries(listing: AgentToolListing) -> [String] {
            if toolsAll { return ["all"] }
            var out: [String] = []
            var seen: Set<String> = []
            func add(_ entry: String) {
                if seen.insert(entry).inserted { out.append(entry) }
            }
            for tool in listing.tools where builtinChosen(tool.name) { add(tool.name) }
            for missing in missingTools where missing.isChosen { add(missing.name) }
            return out
        }

        func skillEntries(listing: AgentToolListing) -> [String] {
            if skillsAll { return ["all"] }
            var out: [String] = []
            var seen: Set<String> = []
            func add(_ entry: String) {
                if seen.insert(entry).inserted { out.append(entry) }
            }
            for skill in listing.skills where skillChosen(skill.name) { add(skill.name) }
            for missing in missingSkills where missing.isChosen { add(missing.name) }
            return out
        }

        /// Splits a `<server>/<tool>` entry at its first slash. Nil for an entry with no tool
        /// part, which names no tool of any server.
        static func partial(_ entry: String) -> (server: String, tool: String)? {
            guard let index = entry.firstIndex(of: "/") else { return nil }
            let server = String(entry[..<index])
            let tool = String(entry[entry.index(after: index)...])
            return tool.isEmpty ? nil : (server, tool)
        }
    }

    /// The listing the choice was built on.
    public let listing: AgentToolListing
    /// Which sections the choice has.
    public let kind: Kind
    /// The lists the agent holds, kept so a newer listing and a discard know what it is.
    private var heldServers: [String]
    private var heldTools: [String]
    private var heldSkills: [String]
    /// The entries the lists the agent holds make against the current listing.
    private var baseline: Entries
    private var choice: Choice

    /// Builds the choice from a listing. What the listing says the agent holds is the baseline,
    /// so opening the checklist changes nothing until the operator switches something.
    public init(listing: AgentToolListing, kind: Kind = .fundi) {
        let tools = kind == .fundi ? listing.chosenTools : ["all"]
        let skills = kind == .fundi ? listing.chosenSkills : ["all"]
        self.init(
            listing: listing, kind: kind,
            servers: listing.chosenServers, tools: tools, skills: skills,
            heldServers: listing.chosenServers, heldTools: tools, heldSkills: skills)
    }

    private init(
        listing: AgentToolListing, kind: Kind,
        servers: [String], tools: [String], skills: [String],
        heldServers: [String], heldTools: [String], heldSkills: [String]
    ) {
        self.listing = listing
        self.kind = kind
        self.heldServers = heldServers
        self.heldTools = heldTools
        self.heldSkills = heldSkills

        var choice = Choice()
        if kind == .claude {
            choice.toolsAll = true
            choice.skillsAll = true
        }
        choice.applyServers(servers, listing: listing)
        if kind == .fundi {
            choice.applyTools(tools, listing: listing)
            choice.applySkills(skills, listing: listing)
        }
        self.choice = choice

        var held = Choice()
        if kind == .claude {
            held.toolsAll = true
            held.skillsAll = true
        }
        held.applyServers(heldServers, listing: listing)
        if kind == .fundi {
            held.applyTools(heldTools, listing: listing)
            held.applySkills(heldSkills, listing: listing)
        }
        baseline = Entries(
            servers: held.serverEntries(listing: listing),
            tools: held.toolEntries(listing: listing),
            skills: held.skillEntries(listing: listing))
    }

    // MARK: - Listing updates

    /// Takes a newer listing, keeping the choice and what the agent holds. A section the
    /// operator changed keeps the entries they chose; an untouched section takes the new
    /// listing's own lists, so a pattern the listing now matches differently is not a change.
    /// Entries the new listing does not have become not-here rows.
    public mutating func updateListing(_ listing: AgentToolListing) {
        let servers = serverEntries
        let tools = toolEntries
        let skills = skillEntries
        let serversChanged = servers != baseline.servers
        let toolsChanged = kind == .fundi && tools != baseline.tools
        let skillsChanged = kind == .fundi && skills != baseline.skills
        let heldTools = kind == .fundi ? listing.chosenTools : ["all"]
        let heldSkills = kind == .fundi ? listing.chosenSkills : ["all"]
        self = AgentToolSelection(
            listing: listing, kind: kind,
            servers: serversChanged ? servers : listing.chosenServers,
            tools: toolsChanged ? tools : heldTools,
            skills: skillsChanged ? skills : heldSkills,
            heldServers: listing.chosenServers, heldTools: heldTools, heldSkills: heldSkills)
    }

    /// Takes `servers`, `tools` and `skills` as what the agent holds, after a save took them: a
    /// list that was sent becomes the held and baseline list, and nil leaves one that did not
    /// change. The choice itself is untouched, so a box toggled while the save was in flight
    /// stays unsaved.
    public mutating func markSaved(servers: [String]?, tools: [String]?, skills: [String]?) {
        if let servers { heldServers = servers }
        if kind == .fundi {
            if let tools { heldTools = tools }
            if let skills { heldSkills = skills }
        }
        let held = AgentToolSelection(
            listing: listing, kind: kind,
            servers: heldServers, tools: heldTools, skills: heldSkills,
            heldServers: heldServers, heldTools: heldTools, heldSkills: heldSkills)
        baseline = held.baseline
    }

    /// Takes the current choice as what the agent holds, after a save took it. A list that
    /// changed is now the explicit entries the save sent; one that did not stays as it was.
    public mutating func markSaved() {
        markSaved(servers: serversToSend, tools: toolsToSend, skills: skillsToSend)
    }

    /// Drops a staged change: the choice goes back to the lists the agent holds.
    public mutating func reset() {
        self = AgentToolSelection(
            listing: listing, kind: kind,
            servers: heldServers, tools: heldTools, skills: heldSkills,
            heldServers: heldServers, heldTools: heldTools, heldSkills: heldSkills)
    }

    // MARK: - Rows

    /// Every MCP server as the checklist draws it: the listed ones, then the stored entries the
    /// listing does not have.
    public var servers: [Server] {
        var rows = listing.servers.map { server in
            let state = choice.serverState(server)
            let tools = server.tools.map { tool in
                Tool(
                    name: tool.name, detail: tool.detail, bytes: tool.bytes,
                    isChosen: choice.toolChosen(server, tool.name), isHere: true)
            }
            let chosen = tools.filter(\.isChosen)
            return Server(
                name: server.name, isListed: server.isListed, error: server.error,
                listedAt: server.listedAt, tools: tools, state: state,
                chosenCount: chosen.count, totalCount: tools.count,
                chosenBytes: chosen.reduce(0) { $0 + $1.bytes },
                totalBytes: tools.reduce(0) { $0 + $1.bytes }, isHere: true)
        }
        for missing in choice.missingServers {
            rows.append(
                Server(
                    name: missing.name, isListed: false, error: "", listedAt: nil, tools: [],
                    state: missing.isChosen ? .on : .off, chosenCount: 0, totalCount: 0,
                    chosenBytes: 0, totalBytes: 0, isHere: false))
        }
        return rows
    }

    /// The built-in tools as the checklist draws them: the listed ones, then the stored names
    /// the listing does not have. A claude agent has no built-in tools to choose.
    public var builtins: [Tool] {
        guard kind == .fundi else { return [] }
        var rows = listing.tools.map { tool in
            Tool(
                name: tool.name, detail: tool.detail, bytes: tool.bytes,
                isChosen: choice.builtinChosen(tool.name), isHere: true)
        }
        for missing in choice.missingTools {
            rows.append(
                Tool(
                    name: missing.name, detail: "", bytes: 0, isChosen: missing.isChosen,
                    isHere: false))
        }
        return rows
    }

    /// The skills as the checklist draws them: the listed ones, then the stored names the
    /// listing does not have. A claude agent has no skills to choose.
    public var skills: [Skill] {
        guard kind == .fundi else { return [] }
        var rows = listing.skills.map { skill in
            Skill(
                name: skill.name, detail: skill.detail,
                isChosen: choice.skillChosen(skill.name), isHere: true)
        }
        for missing in choice.missingSkills {
            rows.append(
                Skill(name: missing.name, detail: "", isChosen: missing.isChosen, isHere: false))
        }
        return rows
    }

    /// The state of the built-in tools row.
    public var builtinsState: State {
        guard kind == .fundi else { return .off }
        return sectionState(
            listing.tools.map(\.name), all: choice.toolsAll, chosen: choice.builtinChosen)
    }

    /// The state of the skills row.
    public var skillsState: State {
        guard kind == .fundi else { return .off }
        return sectionState(
            listing.skills.map(\.name), all: choice.skillsAll, chosen: choice.skillChosen)
    }

    private func sectionState(
        _ names: [String], all: Bool, chosen: (String) -> Bool
    ) -> State {
        if all { return .on }
        guard !names.isEmpty else { return .off }
        let count = names.filter(chosen).count
        if count == 0 { return .off }
        return count == names.count ? .on : .some
    }

    /// The listed built-in tools chosen.
    public var chosenBuiltinCount: Int {
        guard kind == .fundi else { return 0 }
        return listing.tools.filter { choice.builtinChosen($0.name) }.count
    }

    public var builtinCount: Int { kind == .fundi ? listing.tools.count : 0 }

    public var chosenBuiltinBytes: Int64 {
        guard kind == .fundi else { return 0 }
        return listing.tools.filter { choice.builtinChosen($0.name) }
            .reduce(0) { $0 + $1.bytes }
    }

    public var builtinBytes: Int64 {
        guard kind == .fundi else { return 0 }
        return listing.tools.reduce(0) { $0 + $1.bytes }
    }

    /// The listed skills chosen.
    public var chosenSkillCount: Int {
        guard kind == .fundi else { return 0 }
        return listing.skills.filter { choice.skillChosen($0.name) }.count
    }

    public var skillCount: Int { kind == .fundi ? listing.skills.count : 0 }

    /// The listed tools chosen, across servers and built-ins. A kept name the listing lacks is
    /// not counted: it has no count or size here.
    public var chosenCount: Int {
        let onServers = listing.servers.reduce(0) { sum, server in
            sum + server.tools.filter { choice.toolChosen(server, $0.name) }.count
        }
        return onServers + chosenBuiltinCount
    }

    public var totalCount: Int {
        listing.servers.reduce(0) { $0 + $1.tools.count } + builtinCount
    }

    public var chosenBytes: Int64 {
        let onServers = listing.servers.reduce(Int64(0)) { sum, server in
            sum
                + server.tools.filter { choice.toolChosen(server, $0.name) }
                .reduce(0) { $0 + $1.bytes }
        }
        return onServers + chosenBuiltinBytes
    }

    public var totalBytes: Int64 {
        listing.servers.reduce(0) { $0 + $1.tools.reduce(0) { $0 + $1.bytes } } + builtinBytes
    }

    /// The chosen tools as an estimated token count.
    public var chosenSizeText: String { Self.sizeText(chosenBytes) }

    /// All the listed tools as an estimated token count.
    public var totalSizeText: String { Self.sizeText(totalBytes) }

    /// Sizes are estimates, at four bytes a token.
    public static func sizeText(_ bytes: Int64) -> String {
        ToolChecklist.sizeText(bytes)
    }

    /// Turns a section the operator switched back to every entry the listing has into the
    /// untouched `all` list when that is what the agent holds, so a box switched off and back
    /// on is no change and sends nothing.
    private mutating func normalize() {
        if baseline.servers == ["all"], choice.coversEveryServer(listing: listing) {
            choice.serversAll = true
            choice.wholeServers = []
            choice.serverTools = [:]
        }
        if baseline.tools == ["all"], choice.coversEveryBuiltin(listing: listing) {
            choice.toolsAll = true
            choice.builtins = []
        }
        if baseline.skills == ["all"], choice.coversEverySkill(listing: listing) {
            choice.skillsAll = true
            choice.skills = []
        }
    }

    // MARK: - Switching

    /// Switches a server row: on chooses the whole server, which is how a server whose tools are
    /// not known is chosen, and off chooses none of it. For a stored entry the listing does not
    /// have, on keeps it and off drops it.
    public mutating func switchServer(_ name: String, chosen: Bool) {
        if let server = listing.servers.first(where: { $0.name == name }) {
            let state = choice.serverState(server)
            if chosen {
                guard state != .on else { return }
                choice.wholeServers.insert(name)
                choice.serverTools[name] = nil
            } else {
                guard state != .off else { return }
                choice.materializeServers(listing)
                choice.wholeServers.remove(name)
                choice.serverTools[name] = nil
            }
        } else if let index = choice.missingServers.firstIndex(where: { $0.name == name }) {
            choice.missingServers[index].isChosen = chosen
        }
        normalize()
    }

    /// Switches one tool of a listed server. Off on a whole server leaves the rest as a partial
    /// server, one `<server>/<tool>` entry per chosen tool.
    public mutating func switchTool(_ name: String, ofServer server: String, chosen: Bool) {
        guard let listed = listing.servers.first(where: { $0.name == server }),
            listed.tools.contains(where: { $0.name == name })
        else { return }
        guard choice.toolChosen(listed, name) != chosen else { return }
        let tools = listed.tools.map(\.name)
        choice.materializeServers(listing)
        if chosen {
            var selected = choice.serverTools[listed.name] ?? []
            selected.insert(name)
            if selected.count == tools.count {
                choice.serverTools[listed.name] = nil
                choice.wholeServers.insert(listed.name)
            } else {
                choice.serverTools[listed.name] = selected
            }
            normalize()
            return
        }
        if choice.wholeServers.remove(listed.name) != nil {
            let rest = Set(tools.filter { $0 != name })
            choice.serverTools[listed.name] = rest.isEmpty ? nil : rest
        } else {
            choice.serverTools[listed.name]?.remove(name)
            if choice.serverTools[listed.name]?.isEmpty == true {
                choice.serverTools[listed.name] = nil
            }
        }
        normalize()
    }

    /// Switches one built-in tool, or a stored name the listing does not have.
    public mutating func switchBuiltin(_ name: String, chosen: Bool) {
        guard kind == .fundi else { return }
        if listing.tools.contains(where: { $0.name == name }) {
            guard choice.builtinChosen(name) != chosen else { return }
            choice.materializeTools(listing)
            if chosen {
                choice.builtins.insert(name)
            } else {
                choice.builtins.remove(name)
            }
        } else if let index = choice.missingTools.firstIndex(where: { $0.name == name }) {
            choice.missingTools[index].isChosen = chosen
        }
        normalize()
    }

    /// Switches every listed built-in tool. Unticking also unticks the stored names the listing
    /// does not have, so the group sends none of them; those rows stay, unticked.
    public mutating func switchBuiltins(_ chosen: Bool) {
        guard kind == .fundi else { return }
        choice.toolsAll = chosen
        if !chosen {
            choice.builtins = []
            for index in choice.missingTools.indices { choice.missingTools[index].isChosen = false }
        }
        normalize()
    }

    /// Switches one skill, or a stored name the listing does not have.
    public mutating func switchSkill(_ name: String, chosen: Bool) {
        guard kind == .fundi else { return }
        if listing.skills.contains(where: { $0.name == name }) {
            guard choice.skillChosen(name) != chosen else { return }
            choice.materializeSkills(listing)
            if chosen {
                choice.skills.insert(name)
            } else {
                choice.skills.remove(name)
            }
        } else if let index = choice.missingSkills.firstIndex(where: { $0.name == name }) {
            choice.missingSkills[index].isChosen = chosen
        }
        normalize()
    }

    /// Switches every listed skill. Unticking also unticks the stored names the listing does not
    /// have, so the group sends none of them; those rows stay, unticked.
    public mutating func switchSkills(_ chosen: Bool) {
        guard kind == .fundi else { return }
        choice.skillsAll = chosen
        if !chosen {
            choice.skills = []
            for index in choice.missingSkills.indices { choice.missingSkills[index].isChosen = false }
        }
        normalize()
    }

    // MARK: - Searching

    /// The rows that answer `query` by name, matched without regard to case. A server whose name
    /// matches keeps every tool; a server that has only matching tools keeps only those.
    /// Built-in tools and skills match by their own name. An empty query matches everything.
    public func filtered(_ query: String) -> Matches {
        let needle = ToolChecklist.needle(query)
        let rows = servers
        guard !needle.isEmpty else {
            return Matches(servers: rows, builtins: builtins, skills: skills)
        }
        var matchedServers: [Server] = []
        for server in rows {
            if ToolChecklist.matches(server.name, needle: needle) {
                matchedServers.append(server)
                continue
            }
            let tools = server.tools.filter { ToolChecklist.matches($0.name, needle: needle) }
            guard !tools.isEmpty else { continue }
            matchedServers.append(
                Server(
                    name: server.name, isListed: server.isListed, error: server.error,
                    listedAt: server.listedAt, tools: tools, state: server.state,
                    chosenCount: server.chosenCount, totalCount: server.totalCount,
                    chosenBytes: server.chosenBytes, totalBytes: server.totalBytes,
                    isHere: server.isHere))
        }
        return Matches(
            servers: matchedServers,
            builtins: builtins.filter { ToolChecklist.matches($0.name, needle: needle) },
            skills: skills.filter { ToolChecklist.matches($0.name, needle: needle) })
    }

    // MARK: - Entries to send

    /// The mcp_servers list the current choice makes, whether or not it changed: a whole server
    /// is its name, a partial server is one `<server>/<tool>` entry per chosen tool, and a
    /// stored entry the listing does not have is kept verbatim.
    public var serverEntries: [String] { choice.serverEntries(listing: listing) }

    /// The tools list the current choice makes, whether or not it changed.
    public var toolEntries: [String] {
        kind == .fundi ? choice.toolEntries(listing: listing) : ["all"]
    }

    /// The skills list the current choice makes, whether or not it changed.
    public var skillEntries: [String] {
        kind == .fundi ? choice.skillEntries(listing: listing) : ["all"]
    }

    /// The mcp_servers list to send, or nil when it did not change.
    public var serversToSend: [String]? {
        let entries = serverEntries
        return entries == baseline.servers ? nil : entries
    }

    /// The tools list to send, or nil when it did not change. A claude agent sends none.
    public var toolsToSend: [String]? {
        guard kind == .fundi else { return nil }
        let entries = toolEntries
        return entries == baseline.tools ? nil : entries
    }

    /// The skills list to send, or nil when it did not change. A claude agent sends none.
    public var skillsToSend: [String]? {
        guard kind == .fundi else { return nil }
        let entries = skillEntries
        return entries == baseline.skills ? nil : entries
    }

    // MARK: - Summaries

    /// What the agent holds in one line: "all", "none", or the names, such as "alpha (2
    /// tools), beta; built-in bash, read; skills probe".
    public var summary: String {
        Self.summary(servers: heldServers, tools: heldTools, skills: heldSkills, kind: kind)
    }

    /// A set of stored lists in one line, such as "alpha, beta; built-in bash, read; skills
    /// probe", "all" or "none". A nil list is everything, and a claude agent names its rafiki MCP
    /// servers alone.
    public static func summary(
        servers: [String]?, tools: [String]?, skills: [String]?, kind: Kind = .fundi
    ) -> String {
        let serversText = ClaudeToolSelection.serverSummary(servers)
        if kind == .claude { return serversText }
        let toolsText = ClaudeToolSelection.toolSummary(tools)
        let skillsText = ClaudeToolSelection.toolSummary(skills)
        if serversText == "all" && toolsText == "all" && skillsText == "all" { return "all" }
        if serversText == "none" && toolsText == "none" && skillsText == "none" { return "none" }
        var parts: [String] = []
        if serversText != "all" {
            parts.append(serversText == "none" ? "no servers" : serversText)
        }
        if toolsText != "all" {
            parts.append(toolsText == "none" ? "no built-in tools" : "built-in \(toolsText)")
        }
        if skillsText != "all" {
            parts.append(skillsText == "none" ? "no skills" : "skills \(skillsText)")
        }
        return parts.joined(separator: "; ")
    }
}

/// How the daemon matches one MCP server entry, as `secrets.Match` in rafiki's
/// `pkg/secrets/pattern.go` does: `all` matches everything, `*` any run of characters and `?`
/// one. Change both together.
enum AgentPattern {
    static func matches(_ pattern: String, _ name: String) -> Bool {
        if pattern == "all" { return true }
        let p = Array(pattern)
        let n = Array(name)
        var pi = 0
        var ni = 0
        var star = -1
        var restart = 0
        while ni < n.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == n[ni]) {
                pi += 1
                ni += 1
            } else if pi < p.count && p[pi] == "*" {
                star = pi
                restart = ni
                pi += 1
            } else if star >= 0 {
                pi = star + 1
                restart += 1
                ni = restart
            } else {
                return false
            }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}

/// Reads what a fundi or claude child's tools could be, and holds the answer of the newest load
/// only.
@MainActor @Observable
public final class AgentToolStore {
    public enum State: Equatable, Sendable {
        case loading
        case loaded(AgentToolListing)
        case failed(String)
    }

    public private(set) var state: State = .loading

    private let client: RafikiClient
    /// Counts the loads, so an answer for an older one is dropped.
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(client: RafikiClient) { self.client = client }

    isolated deinit { task?.cancel() }

    /// Starts a listing for `childID`, replacing any that is running. `refresh` connects to each
    /// server instead of using its saved tool list. The newest load is the one shown.
    public func load(childID: String, refresh: Bool = false) {
        loads += 1
        let mine = loads
        state = .loading
        task?.cancel()
        let client = client
        task = Task { @MainActor [weak self] in
            do {
                let response = try await Self.read(client, childID: childID, refresh: refresh)
                guard let self, mine == loads else { return }
                state = .loaded(AgentToolListing(response))
            } catch {
                guard let self, mine == loads else { return }
                state = .failed(Self.text(error))
            }
        }
    }

    /// Why a listing failed, in the words the person reads.
    nonisolated static func text(_ error: any Error) -> String {
        guard let rafiki = error as? RafikiError else {
            let described = error.localizedDescription
            return described.isEmpty ? fallback : described
        }
        switch rafiki.kind {
        case .other(.unimplemented):
            return "This server cannot list an agent's tools. Update it to change them."
        default:
            return rafiki.message.isEmpty ? fallback : rafiki.message
        }
    }

    private nonisolated static let fallback = "The agent's tools did not load."

    /// Kept off the main actor so the request closure is not isolated to it.
    private nonisolated static func read(
        _ client: RafikiClient, childID: String, refresh: Bool
    ) async throws -> Rafiki_V1_ListAgentToolsResponse {
        try await client.call {
            await $0.listAgentTools(
                request: .with {
                    $0.childID = childID
                    $0.refresh = refresh
                })
        }
    }
}
