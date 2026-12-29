import Foundation
import Observation
import RafikiSDK

/// What Claude Code would load for a claude child on its machine: its MCP servers with their
/// tools, and its built-in tools, as one listing answers.
public struct ClaudeToolListing: Equatable, Sendable {
    public struct Tool: Identifiable, Equatable, Sendable {
        /// The tool's name without the mcp__<server>__ prefix for a server's tool.
        public let name: String
        /// The length of the tool's compact schema JSON in bytes.
        public let bytes: Int64

        public init(name: String, bytes: Int64) {
            self.name = name
            self.bytes = bytes
        }

        public var id: String { name }
    }

    public struct Server: Identifiable, Equatable, Sendable {
        /// Claude Code's own name for the server.
        public let name: String
        /// What a selection may call the server, such as "linear".
        public let shortName: String
        /// Claude Code's own word for the server, such as connected or needs-auth.
        public let status: String
        public let tools: [Tool]

        public init(name: String, shortName: String, status: String, tools: [Tool]) {
            self.name = name
            self.shortName = shortName
            self.status = status
            self.tools = tools
        }

        public var id: String { name }

        /// The name the checklist draws: the short name, or the name when it has none.
        public var title: String { shortName.isEmpty ? name : shortName }
    }

    public let servers: [Server]
    public let builtins: [Tool]
    /// When the machine answered the listing, or nil when it did not say.
    public let listedAt: Date?

    public init(servers: [Server], builtins: [Tool], listedAt: Date? = nil) {
        self.servers = servers
        self.builtins = builtins
        self.listedAt = listedAt
    }

    public init(_ response: Rafiki_V1_ListClaudeToolsResponse) {
        servers = response.servers.map { server in
            Server(
                name: server.name, shortName: server.shortName, status: server.status,
                tools: server.tools.map { Tool(name: $0.name, bytes: $0.bytes) })
        }
        builtins = response.builtins.map { Tool(name: $0.name, bytes: $0.bytes) }
        listedAt = response.hasListedAt ? response.listedAt.date : nil
    }
}

/// One claude child's choice of Claude Code's own MCP servers and built-in tools, edited against
/// a listing of what the machine has.
///
/// The stored lists are tri-state: absent or the single entry `all` means everything, an empty
/// list means none, and any other list names the entries. The choice is switched as rows, and the
/// two lists to send come from it: nil for a list that did not change.
public struct ClaudeToolSelection: Equatable, Sendable {
    /// What a row's checkbox shows: every tool chosen, none, or only some.
    public enum State: Equatable, Sendable {
        case on, off, some
    }

    /// One tool of a server, or one built-in tool, as the checklist draws it.
    public struct Tool: Identifiable, Equatable, Sendable {
        public let name: String
        public let bytes: Int64
        public let isChosen: Bool
        /// False for a stored name the listing does not have.
        public let isHere: Bool

        public var id: String { name }

        /// The size as an estimated token count.
        public var sizeText: String { ClaudeToolSelection.sizeText(bytes) }
    }

    /// One MCP server as the checklist draws it, or a stored entry the listing does not have.
    public struct Server: Identifiable, Equatable, Sendable {
        /// Claude Code's own name, or the stored entry for a name the listing does not have.
        public let name: String
        /// What a selection may call the server, or the stored entry when the listing lacks it.
        public let shortName: String
        /// Claude Code's own word for the server, empty when the listing lacks it.
        public let status: String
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

        /// The name the checklist draws: the short name, or the name when it has none.
        public var title: String { shortName.isEmpty ? name : shortName }

        /// The count the row shows, such as "4 of 181 tools".
        public var countText: String {
            "\(chosenCount) of \(totalCount) tool\(totalCount == 1 ? "" : "s")"
        }

        /// The server's listed size as an estimated token count.
        public var sizeText: String { ClaudeToolSelection.sizeText(totalBytes) }
    }

    /// The rows a search leaves.
    public struct Matches: Equatable, Sendable {
        public let servers: [Server]
        public let builtins: [Tool]
    }

    private enum Choice: Equatable {
        case off
        case only(Set<String>)
        case all
    }

    private struct Missing: Equatable {
        let name: String
        var isChosen: Bool
    }

    private let listing: ClaudeToolListing
    /// The lists the choice was built from, kept so a newer listing can rebuild it.
    private var storedServers: [String]?
    private var storedTools: [String]?
    private var choices: [String: Choice]
    private var missingServers: [Missing]
    private var missingBuiltins: [Missing]
    private var builtinChoice: Choice
    private var baselineServers: [String]
    private var baselineTools: [String]

    /// Builds the choice from what a listing found and the agent's stored lists. A stored list
    /// that is nil, or holds the single entry `all`, chooses everything.
    public init(listing: ClaudeToolListing, servers: [String]?, tools: [String]?) {
        self.listing = listing
        storedServers = servers
        storedTools = tools
        choices = [:]
        missingServers = []
        missingBuiltins = []
        builtinChoice = .off
        baselineServers = []
        baselineTools = []

        for server in listing.servers { choices[server.name] = .off }
        if let servers, !servers.contains("all") {
            for entry in servers where !entry.isEmpty { apply(serverEntry: entry) }
        } else {
            for server in listing.servers { choices[server.name] = .all }
        }
        for server in listing.servers {
            choices[server.name] = Self.normalized(
                choices[server.name] ?? .off, tools: server.tools.map(\.name))
        }

        if let tools, !tools.contains("all") {
            let known = Set(listing.builtins.map(\.name))
            var names: Set<String> = []
            for name in tools where !name.isEmpty {
                if known.contains(name) {
                    names.insert(name)
                } else {
                    missingBuiltins.append(Missing(name: name, isChosen: true))
                }
            }
            builtinChoice = Self.normalized(.only(names), tools: listing.builtins.map(\.name))
        } else {
            builtinChoice = .all
        }

        baselineServers = makeServerEntries()
        baselineTools = makeToolEntries()
    }

    /// Takes a newer listing from the machine, keeping the choice and what the agent holds. A
    /// list that changed is sent as the exact choice, so a server or tool the new listing adds
    /// is chosen only while nothing changed; an absent or `all` list chooses everything.
    public mutating func updateListing(_ listing: ClaudeToolListing) {
        let entries = serverEntries
        let tools = toolEntries
        let serversChanged = entries != baselineServers
        let toolsChanged = tools != baselineTools
        let heldServers = baselineServers
        let heldTools = baselineTools
        self = ClaudeToolSelection(
            listing: listing,
            servers: serversChanged ? entries : storedServers,
            tools: toolsChanged ? tools : storedTools)
        if serversChanged { baselineServers = heldServers }
        if toolsChanged { baselineTools = heldTools }
    }

    /// When the machine answered the listing this choice came from, or nil when it did not say.
    public var listedAt: Date? { listing.listedAt }

    // MARK: - Rows

    /// Every server as the checklist draws it: the listed ones, then the stored entries the
    /// listing does not have.
    public var servers: [Server] {
        var rows = listing.servers.map(row(for:))
        for missing in missingServers {
            rows.append(
                Server(
                    name: missing.name, shortName: missing.name, status: "", tools: [],
                    state: missing.isChosen ? .on : .off, chosenCount: 0, totalCount: 0,
                    chosenBytes: 0, totalBytes: 0, isHere: false))
        }
        return rows
    }

    /// The built-in tools as the checklist draws them: the listed ones, then the stored names the
    /// listing does not have.
    public var builtins: [Tool] {
        var rows = listing.builtins.map { tool in
            Tool(
                name: tool.name, bytes: tool.bytes,
                isChosen: Self.isChosen(tool.name, in: builtinChoice), isHere: true)
        }
        for missing in missingBuiltins {
            rows.append(Tool(name: missing.name, bytes: 0, isChosen: missing.isChosen, isHere: false))
        }
        return rows
    }

    /// The state of the built-in tools row.
    public var builtinsState: State { Self.state(of: builtinChoice) }

    /// The listed built-in tools chosen.
    public var chosenBuiltinCount: Int {
        listing.builtins.filter { Self.isChosen($0.name, in: builtinChoice) }.count
    }

    public var builtinCount: Int { listing.builtins.count }

    public var chosenBuiltinBytes: Int64 {
        listing.builtins.filter { Self.isChosen($0.name, in: builtinChoice) }
            .reduce(0) { $0 + $1.bytes }
    }

    public var builtinBytes: Int64 {
        listing.builtins.reduce(0) { $0 + $1.bytes }
    }

    /// The listed tools chosen, across servers and built-ins. A kept name the listing lacks is not
    /// counted: it has no count or size here.
    public var chosenCount: Int {
        let onServers = listing.servers.reduce(0) { sum, server in
            sum
                + server.tools.filter {
                    Self.isChosen($0.name, in: choices[server.name] ?? .off)
                }.count
        }
        return onServers + chosenBuiltinCount
    }

    public var totalCount: Int {
        listing.servers.reduce(0) { $0 + $1.tools.count } + builtinCount
    }

    public var chosenBytes: Int64 {
        let onServers = listing.servers.reduce(Int64(0)) { sum, server in
            sum
                + server.tools.filter {
                    Self.isChosen($0.name, in: choices[server.name] ?? .off)
                }.reduce(0) { $0 + $1.bytes }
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
        ContextBreakdown.tokensText(bytes / 4)
    }

    // MARK: - Switching

    /// Switches a server row: on chooses every listed tool of that server, off chooses none. For
    /// a stored entry the listing does not have, on keeps it and off drops it.
    public mutating func switchServer(_ name: String, chosen: Bool) {
        if let server = listing.servers.first(where: { $0.name == name }) {
            choices[server.name] = chosen ? .all : .off
        } else if let index = missingServers.firstIndex(where: { $0.name == name }) {
            missingServers[index].isChosen = chosen
        }
    }

    /// Switches one tool of a listed server.
    public mutating func switchTool(_ name: String, ofServer server: String, chosen: Bool) {
        guard let listed = listing.servers.first(where: { $0.name == server }),
            listed.tools.contains(where: { $0.name == name })
        else { return }
        let tools = listed.tools.map(\.name)
        switch choices[listed.name] ?? .off {
        case .off:
            choices[listed.name] = chosen ? Self.normalized(.only([name]), tools: tools) : .off
        case .all:
            guard !chosen else { return }
            choices[listed.name] = Self.normalized(
                .only(Set(tools).subtracting([name])), tools: tools)
        case .only(let names):
            let next = chosen ? names.union([name]) : names.subtracting([name])
            choices[listed.name] = Self.normalized(.only(next), tools: tools)
        }
    }

    /// Switches one built-in tool, or a stored name the listing does not have.
    public mutating func switchBuiltin(_ name: String, chosen: Bool) {
        let tools = listing.builtins.map(\.name)
        if tools.contains(name) {
            var names = Set(tools.filter { Self.isChosen($0, in: builtinChoice) })
            if chosen { names.insert(name) } else { names.remove(name) }
            builtinChoice = Self.normalized(.only(names), tools: tools)
        } else if let index = missingBuiltins.firstIndex(where: { $0.name == name }) {
            missingBuiltins[index].isChosen = chosen
        }
    }

    /// Switches every listed built-in tool.
    public mutating func switchBuiltins(_ chosen: Bool) {
        builtinChoice = chosen ? .all : .off
    }

    // MARK: - Searching

    /// The rows that answer `query` by name, matched without regard to case. A server whose name
    /// or short name matches keeps every tool; a server that has only matching tools keeps only
    /// those; built-in tools match by their own name. An empty query matches everything.
    public func filtered(_ query: String) -> Matches {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rows = servers
        guard !needle.isEmpty else {
            return Matches(servers: rows, builtins: builtins)
        }
        var matchedServers: [Server] = []
        for server in rows {
            if server.name.lowercased().contains(needle)
                || server.shortName.lowercased().contains(needle)
            {
                matchedServers.append(server)
                continue
            }
            let tools = server.tools.filter { $0.name.lowercased().contains(needle) }
            guard !tools.isEmpty else { continue }
            matchedServers.append(
                Server(
                    name: server.name, shortName: server.shortName, status: server.status,
                    tools: tools, state: server.state, chosenCount: server.chosenCount,
                    totalCount: server.totalCount, chosenBytes: server.chosenBytes,
                    totalBytes: server.totalBytes, isHere: server.isHere))
        }
        return Matches(
            servers: matchedServers,
            builtins: builtins.filter { $0.name.lowercased().contains(needle) })
    }

    // MARK: - Entries to send

    /// The claude_mcp_servers list the current choice makes, whether or not it changed.
    ///
    /// A whole server is its short name, unless another listed server shares that short name and
    /// was chosen differently, in which case it is the full name. A partial server is one
    /// `<name>/<tool>` entry per chosen tool. A stored entry the listing does not have is kept as
    /// it is.
    public var serverEntries: [String] { makeServerEntries() }

    /// The claude_tools list the current choice makes, whether or not it changed.
    public var toolEntries: [String] { makeToolEntries() }

    /// The claude_mcp_servers list to send, or nil when it did not change.
    public var serversToSend: [String]? {
        let entries = makeServerEntries()
        return entries == baselineServers ? nil : entries
    }

    /// The claude_tools list to send, or nil when it did not change.
    public var toolsToSend: [String]? {
        let entries = makeToolEntries()
        return entries == baselineTools ? nil : entries
    }

    /// Takes the current choice as what the agent holds, after a save took it. A list that
    /// changed is now the explicit entries the save sent; one that did not stays as it was.
    public mutating func markSaved() {
        let servers = makeServerEntries()
        let tools = makeToolEntries()
        if servers != baselineServers { storedServers = servers }
        if tools != baselineTools { storedTools = tools }
        baselineServers = servers
        baselineTools = tools
    }

    // MARK: - Summaries

    /// A stored claude_mcp_servers list in one line, such as "claude_docs, linear (4 tools)",
    /// "all" or "none".
    public static func serverSummary(_ servers: [String]?) -> String {
        guard let servers else { return "all" }
        if servers.contains("all") { return "all" }
        guard !servers.isEmpty else { return "none" }
        var order: [String] = []
        var whole: Set<String> = []
        var partial: [String: [String]] = [:]
        for entry in servers where !entry.isEmpty {
            let parts = entry.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(parts[0])
            if parts.count == 2 {
                if partial[name] == nil && !whole.contains(name) { order.append(name) }
                partial[name, default: []].append(String(parts[1]))
            } else {
                if !whole.contains(name) && partial[name] == nil { order.append(name) }
                whole.insert(name)
            }
        }
        return order.map { name in
            if whole.contains(name) { return name }
            let count = Set(partial[name] ?? []).count
            return "\(name) (\(count) tool\(count == 1 ? "" : "s"))"
        }.joined(separator: ", ")
    }

    /// A stored claude_tools list in one line, such as "Skill, WebSearch", "all" or "none".
    public static func toolSummary(_ tools: [String]?) -> String {
        guard let tools else { return "all" }
        if tools.contains("all") { return "all" }
        guard !tools.isEmpty else { return "none" }
        var seen: Set<String> = []
        return tools.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ", ")
    }

    /// A claude child's own tool choice in one line for the edit form: "all", "none", or what it
    /// names, with a part left out when it is all.
    public static func summary(servers: [String]?, tools: [String]?) -> String {
        let serversText = serverSummary(servers)
        let toolsText = toolSummary(tools)
        if serversText == "all" && toolsText == "all" { return "all" }
        if serversText == "none" && toolsText == "none" { return "none" }
        var parts: [String] = []
        if serversText != "all" {
            parts.append(serversText == "none" ? "no Claude servers" : serversText)
        }
        if toolsText != "all" {
            parts.append(toolsText == "none" ? "no built-in tools" : "built-in \(toolsText)")
        }
        return parts.joined(separator: "; ")
    }

    // MARK: - Rules

    private mutating func apply(serverEntry entry: String) {
        let parts = entry.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let serverPart = String(parts[0])
        let toolPart = parts.count == 2 ? String(parts[1]) : nil
        let matched = listing.servers.filter { Self.matches(serverPart, $0) }
        guard !matched.isEmpty else {
            missingServers.append(Missing(name: entry, isChosen: true))
            return
        }
        guard let toolPart else {
            for server in matched { choices[server.name] = .all }
            return
        }
        var found = false
        for server in matched where server.tools.contains(where: { $0.name == toolPart }) {
            found = true
            switch choices[server.name] ?? .off {
            case .all:
                break
            case .off:
                choices[server.name] = .only([toolPart])
            case .only(let names):
                choices[server.name] = .only(names.union([toolPart]))
            }
        }
        if !found {
            missingServers.append(Missing(name: entry, isChosen: true))
        }
    }

    /// A stored entry names a server by its exact name or by its short name, ignoring case.
    private static func matches(_ entry: String, _ server: ClaudeToolListing.Server) -> Bool {
        if entry == server.name { return true }
        let short = server.shortName
        return !short.isEmpty && entry.lowercased() == short.lowercased()
    }

    private static func normalized(_ choice: Choice, tools: [String]) -> Choice {
        guard case .only(let names) = choice else { return choice }
        let kept = names.intersection(Set(tools))
        if kept.isEmpty { return .off }
        return kept.count == tools.count ? .all : .only(kept)
    }

    private static func isChosen(_ name: String, in choice: Choice) -> Bool {
        switch choice {
        case .off: return false
        case .all: return true
        case .only(let names): return names.contains(name)
        }
    }

    private static func state(of choice: Choice) -> State {
        switch choice {
        case .off: return .off
        case .all: return .on
        case .only: return .some
        }
    }

    private func row(for server: ClaudeToolListing.Server) -> Server {
        let choice = choices[server.name] ?? .off
        let tools = server.tools.map { tool in
            Tool(
                name: tool.name, bytes: tool.bytes,
                isChosen: Self.isChosen(tool.name, in: choice), isHere: true)
        }
        let chosen = tools.filter(\.isChosen)
        return Server(
            name: server.name, shortName: server.shortName, status: server.status, tools: tools,
            state: Self.state(of: choice), chosenCount: chosen.count, totalCount: tools.count,
            chosenBytes: chosen.reduce(0) { $0 + $1.bytes },
            totalBytes: tools.reduce(0) { $0 + $1.bytes }, isHere: true)
    }

    private func makeServerEntries() -> [String] {
        var out: [String] = []
        var seen: Set<String> = []
        func add(_ entry: String) {
            if seen.insert(entry).inserted { out.append(entry) }
        }
        let shorts = listing.servers.map { $0.shortName.isEmpty ? $0.name : $0.shortName }
        for (index, server) in listing.servers.enumerated() {
            let choice = choices[server.name] ?? .off
            guard Self.state(of: choice) != .off else { continue }
            var same = true
            for (peer, other) in listing.servers.enumerated() where peer != index {
                if shorts[peer] == shorts[index], (choices[other.name] ?? .off) != choice {
                    same = false
                }
            }
            let name = same ? shorts[index] : server.name
            switch choice {
            case .all:
                add(name)
            case .only(let names):
                for tool in server.tools where names.contains(tool.name) {
                    add("\(name)/\(tool.name)")
                }
            case .off:
                break
            }
        }
        for missing in missingServers where missing.isChosen {
            add(missing.name)
        }
        return out
    }

    private func makeToolEntries() -> [String] {
        var out: [String] = []
        var seen: Set<String> = []
        func add(_ entry: String) {
            if seen.insert(entry).inserted { out.append(entry) }
        }
        for tool in listing.builtins where Self.isChosen(tool.name, in: builtinChoice) {
            add(tool.name)
        }
        for missing in missingBuiltins where missing.isChosen {
            add(missing.name)
        }
        return out
    }
}

/// Reads what Claude Code would load for a claude child, and holds the answer of the newest load
/// only.
@MainActor @Observable
public final class ClaudeToolStore {
    public enum State: Equatable, Sendable {
        case loading
        case loaded(ClaudeToolListing)
        case failed(String)
    }

    public private(set) var state: State = .loading

    private let client: RafikiClient
    /// Counts the loads, so an answer for an older one is dropped.
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(client: RafikiClient) { self.client = client }

    isolated deinit { task?.cancel() }

    /// Starts a listing for `childID`, replacing any that is running. `refresh` asks the machine
    /// again instead of answering from the last listing. The newest one is the one shown.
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
                state = .loaded(ClaudeToolListing(response))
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
            return "This server cannot list Claude's tools. Update it to choose them."
        default:
            return rafiki.message.isEmpty ? fallback : rafiki.message
        }
    }

    private nonisolated static let fallback = "Claude's tools did not load."

    /// Kept off the main actor so the request closure is not isolated to it.
    private nonisolated static func read(
        _ client: RafikiClient, childID: String, refresh: Bool
    ) async throws -> Rafiki_V1_ListClaudeToolsResponse {
        try await client.call {
            await $0.listClaudeTools(
                request: .with {
                    $0.childID = childID
                    $0.refresh = refresh
                })
        }
    }
}
