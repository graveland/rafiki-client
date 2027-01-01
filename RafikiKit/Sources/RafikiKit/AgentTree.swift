import Foundation
import RafikiSDK

/// One agent in the tree, as drawn in the rail.
public struct Agent: Identifiable, Equatable, Sendable {
    public enum Display: String, Sendable {
        case working, waiting, failed, idle, exited
    }

    public let id: String
    public var name: String
    public var model: String
    public var kind: String
    public var cwd: String
    public var parentID: String?
    public var isNative: Bool
    /// Protected from close: the daemon refuses to close it and the sweep skips it.
    public var isCloseProtected = false
    /// The machine status. It is never drawn; `display` is what the eye sees.
    public var status: String
    public var display: Display
    /// Non-empty only when waiting.
    public var waitingOn: String
    /// The operator-facing one-line sentence, or empty.
    public var message: String
    /// Spend in USD, or nil when nothing has reported a cost.
    public var costUSD: Double?
    /// The size of the prompt of the last call, or nil when it is not known.
    public var contextTokens: Int64?
    /// The model's context window, or 0 when the daemon does not know it.
    public var contextWindow: Int64 = 0
    /// The agent's own context warning level, a fraction, or empty for the default.
    public var contextWarning = ""
    /// What the agent's requests carry before any conversation, or nil until the daemon has
    /// measured it.
    public var contextOverheadTokens: Int64?
    /// Why the overhead needs attention, or empty when it does not.
    public var contextOverheadWarning = ""
    /// Claude Code's own MCP servers the agent may use: nil when the daemon did not say (all),
    /// empty when none, otherwise the entries.
    public var claudeMcpServers: [String]?
    /// Claude Code's own built-in tools the agent may use: nil when the daemon did not say (all),
    /// empty when none, otherwise the names.
    public var claudeTools: [String]?
    /// Whether the agent waits on a person rather than on something rafiki handles.
    public var needsOperator: Bool { waitingOn == "operator" || waitingOn == "question" }
    /// The name, or the id when there is no name.
    public var title: String { name.isEmpty ? id : name }
}

/// One drawn row of the tree.
public struct AgentRow: Identifiable, Equatable, Sendable {
    public let agent: Agent
    public let depth: Int
    public let childCount: Int

    public var id: String { agent.id }
}

/// Which context indicators an agent row shows. The overhead warning is the daemon's word about
/// what a request carries before any conversation; the level is how full the window is. Neither
/// changes the unread count, the order of the rows or the agent's state.
public struct AgentRowContext: Equatable, Sendable {
    /// The overhead warning the row shows, or nil when it shows none. The row draws it as
    /// `overheadSymbol` and its accessibility label reads this text.
    public let overheadWarning: String?
    /// The context level the row shows, or nil when it shows none.
    public let level: ContextUsage.Level?

    public static let overheadSymbol = "exclamationmark.triangle"

    /// `narrow` is a row at the narrowest width, where both indicators do not fit: the context
    /// level then wins, and the overhead warning is shown only when it is the one that applies.
    public static func shown(for agent: Agent, narrow: Bool) -> AgentRowContext {
        let level = level(of: agent)
        let warning = agent.contextOverheadWarning.isEmpty ? nil : agent.contextOverheadWarning
        if narrow, level != nil { return AgentRowContext(overheadWarning: nil, level: level) }
        return AgentRowContext(overheadWarning: warning, level: level)
    }

    /// The level a row shows: the agent's own when it is at or above its warning level, and none
    /// for an agent that has exited.
    private static func level(of agent: Agent) -> ContextUsage.Level? {
        guard let usage = ContextUsage(agent), usage.level != .normal, agent.display != .exited
        else { return nil }
        return usage.level
    }
}

/// The agent tree: membership, parentage, display state and cost.
public struct AgentTree: Sendable {
    private static let nativeLabel = "rafiki/native-subagent"

    private struct Entry: Sendable {
        var agent: Agent
        /// The display state the daemon reported, kept so a status change can
        /// recompute `display` without losing the operator-facing state.
        var displayState: String
        /// The waiting reason as reported; `agent.waitingOn` is emptied unless
        /// the display state is waiting.
        var waitingOn: String
        /// Whether an exit has been recorded and not yet superseded by a newer status.
        var exited: Bool
        /// Highest status-family ordinal applied.
        var statusThrough: Int32?
        /// Highest cost-family ordinal applied.
        var costThrough: Int32?
        /// Highest ordinal that set the context size.
        var contextThrough: Int32?
        /// Highest ordinal seen for the follow cursor.
        var ordinal: Int32?
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    /// Installs membership from a first ListChildren answer.
    public mutating func seed(_ summaries: [Rafiki_V1_ChildSummary]) {
        install(summaries, refreshStatus: true)
    }

    /// Replaces membership from a later ListChildren answer. Status and the
    /// display fields move only when the summary is at or above the last status
    /// event applied to the agent.
    public mutating func reconcile(_ summaries: [Rafiki_V1_ChildSummary]) {
        install(summaries, refreshStatus: false)
    }

    /// Applies one stream event. Returns true when membership or parentage must
    /// be read again.
    @discardableResult
    public mutating func apply(_ event: Rafiki_V1_Event) -> Bool {
        let id = event.childID
        guard !id.isEmpty else { return false }

        if case .childSpawned(let spawned)? = event.payload {
            if entries[id] == nil {
                var entry = makeEntry(
                    id: id, name: spawned.name, kind: spawned.kind,
                    parentID: parentID(spawned.parentID), status: "spawning")
                if event.hasOrdinal { entry.ordinal = event.ordinal }
                entries[id] = entry
            } else {
                if entries[id]!.agent.kind.isEmpty && !spawned.kind.isEmpty {
                    entries[id]!.agent.kind = spawned.kind
                }
                if event.hasOrdinal {
                    entries[id]!.ordinal = max(entries[id]!.ordinal ?? event.ordinal, event.ordinal)
                }
            }
            guard !spawned.adoptedChildIds.isEmpty else { return false }
            for adopted in spawned.adoptedChildIds where entries[adopted] != nil {
                entries[adopted]!.agent.parentID = id
            }
            return true
        }

        if event.hasOrdinal, let current = entries[id] {
            entries[id]!.ordinal = max(current.ordinal ?? event.ordinal, event.ordinal)
        }

        if case .childClosed? = event.payload {
            return true
        }

        applyContext(event)
        guard var entry = entries[id] else {
            return true
        }

        switch event.payload {
        case .agentStatus(let status):
            if statusAdmits(&entry, event) {
                if status.state == "exited" {
                    entry.exited = true
                } else if entry.exited && event.hasOrdinal {
                    entry.exited = false
                    entry.displayState = ""
                    entry.waitingOn = ""
                    entry.agent.message = ""
                }
                entry.agent.status = status.state
                refreshDisplay(&entry)
            }
        case .operatorState(let operatorState):
            if statusAdmits(&entry, event) {
                entry.displayState = operatorState.displayState
                entry.waitingOn = operatorState.waitingOn
                entry.agent.message = operatorState.msg
                if operatorState.displayState == "exited" {
                    entry.exited = true
                }
                refreshDisplay(&entry)
            }
        case .childExited:
            if statusAdmits(&entry, event) {
                entry.exited = true
                entry.agent.status = "exited"
                refreshDisplay(&entry)
            }
        case .childRenamed(let renamed):
            if statusAdmits(&entry, event) {
                entry.agent.name = renamed.name
            }
        case .turnEnd(let turnEnd):
            if turnEnd.hasCostUsd, event.hasOrdinal {
                if entry.costThrough.map({ event.ordinal > $0 }) ?? true {
                    entry.agent.costUSD = (entry.agent.costUSD ?? 0) + turnEnd.costUsd
                    entry.costThrough = event.ordinal
                }
            }
        default:
            break
        }

        entries[id] = entry
        return false
    }

    /// Takes the context size from an event, live or past. An event that says nothing about it
    /// changes nothing.
    public mutating func applyContext(_ event: Rafiki_V1_Event) {
        guard event.hasOrdinal, var entry = entries[event.childID],
            entry.contextThrough.map({ event.ordinal > $0 }) ?? true
        else { return }
        switch event.payload {
        case .turnEnd(let turnEnd) where turnEnd.usage.hasInputTokens:
            let usage = turnEnd.usage
            entry.agent.contextTokens =
                usage.inputTokens + usage.cacheReadTokens + usage.cacheWriteTokens
        case .compactionBoundary(let boundary):
            entry.agent.contextTokens = boundary.postTokens > 0 ? Int64(boundary.postTokens) : nil
        default: return
        }
        entry.contextThrough = event.ordinal
        entries[event.childID] = entry
    }

    /// One agent by id.
    public func agent(_ id: String) -> Agent? {
        entries[id]?.agent
    }

    /// Depth first. Only an expanded agent's children are included; nil expands every agent.
    public func rows(expanded: Set<String>?) -> [AgentRow] {
        rows(expanded: expanded, pinned: []).rest
    }

    /// The same rows with the pinned agents taken out, each with what is below it. They come in
    /// the given order and an id the tree does not hold is left out.
    ///
    /// With `hidingExited` an exited agent has a row only when it is pinned, is `selected`, or has
    /// one below it.
    public func rows(
        expanded: Set<String>?, pinned: [String], hidingExited: Bool = false, selected: String? = nil
    ) -> (pinned: [AgentRow], rest: [AgentRow]) {
        let pins = Set(pinned)
        var (roots, children) = tree()
        children = children.mapValues { $0.filter { !pins.contains($0) } }
        if hidingExited {
            let all = children
            func isShown(_ id: String) -> Bool {
                entries[id]?.agent.display != .exited || id == selected
                    || (all[id] ?? []).contains(where: isShown)
            }
            children = all.mapValues { $0.filter(isShown) }
            roots = roots.filter(isShown)
        }
        var visited: Set<String> = []
        func walk(_ id: String, _ depth: Int, into rows: inout [AgentRow]) {
            guard !visited.contains(id), let entry = entries[id] else { return }
            visited.insert(id)
            let childCount = children[id]?.count ?? 0
            rows.append(AgentRow(agent: entry.agent, depth: depth, childCount: childCount))
            guard expanded?.contains(id) ?? true else { return }
            for child in children[id] ?? [] {
                walk(child, depth + 1, into: &rows)
            }
        }
        var top: [AgentRow] = []
        for id in pinned { walk(id, 0, into: &top) }
        var rest: [AgentRow] = []
        for root in roots { walk(root, 0, into: &rest) }
        return (top, rest)
    }

    /// The agents above `id`, nearest first. They must be expanded for it to have a row.
    public func ancestors(of id: String) -> [String] {
        var out: [String] = []
        var seen: Set<String> = [id]
        var current = entries[id]?.agent.parentID
        while let parent = current, entries[parent] != nil, seen.insert(parent).inserted {
            out.append(parent)
            current = entries[parent]?.agent.parentID
        }
        return out
    }

    /// The agents a fleet-wide close takes: the exited ones, leaving out the native subagents,
    /// which close with their parent and that sweep never touches, and the agents protected
    /// from close, which the sweep skips. The daemon's sweep is the authority and answers with
    /// what it closed; this is what the confirmation names.
    public func closableExited() -> [Agent] {
        rows(expanded: nil).map(\.agent).filter {
            !$0.isNative && !$0.isCloseProtected && $0.display == .exited
        }
    }

    /// The exited agents that a fleet-wide close leaves alone.
    public func protectedExited() -> [Agent] {
        rows(expanded: nil).map(\.agent).filter {
            !$0.isNative && $0.isCloseProtected && $0.display == .exited
        }
    }

    /// Every held agent below `id`, depth first.
    public func descendants(of id: String) -> [Agent] {
        guard entries[id] != nil else { return [] }
        let (_, children) = tree()
        var out: [Agent] = []
        var visited: Set<String> = [id]
        func walk(_ id: String) {
            for child in children[id] ?? [] where !visited.contains(child) {
                visited.insert(child)
                if let entry = entries[child] {
                    out.append(entry.agent)
                    walk(child)
                }
            }
        }
        walk(id)
        return out
    }

    /// The agents below `id` that a stop or a close can take. Native subagents are left out, as
    /// the daemon's cascade leaves them out: they end and close with their parent.
    public func subagents(of id: String) -> [Agent] {
        descendants(of: id).filter { !$0.isNative }
    }

    /// Each agent's highest ordinal seen, for the follow cursor.
    public var cursor: [String: Int32] {
        var out: [String: Int32] = [:]
        for (id, entry) in entries {
            if let ordinal = entry.ordinal { out[id] = ordinal }
        }
        return out
    }

    // MARK: - Membership

    private mutating func install(_ summaries: [Rafiki_V1_ChildSummary], refreshStatus: Bool) {
        var listed: Set<String> = []
        for summary in summaries {
            let id = summary.childID
            guard !id.isEmpty else { continue }
            listed.insert(id)
            let existed = entries[id] != nil
            var entry = entries[id] ?? makeEntry(id: id, status: summary.status)
            entry.agent.name = summary.name
            entry.agent.model = summary.model
            entry.agent.kind = summary.kind
            entry.agent.cwd = summary.cwd
            entry.agent.parentID = parentID(summary.parentChildID)
            entry.agent.contextWindow = Int64(summary.contextWindow)
            entry.agent.contextWarning = summary.contextWarning
            entry.agent.contextOverheadTokens =
                summary.hasContextOverheadTokens ? summary.contextOverheadTokens : nil
            entry.agent.contextOverheadWarning = summary.contextOverheadWarning
            entry.agent.claudeMcpServers =
                summary.hasClaudeMcpServers ? summary.claudeMcpServers.items : nil
            entry.agent.claudeTools = summary.hasClaudeTools ? summary.claudeTools.items : nil
            entry.agent.isNative = summary.labels[Self.nativeLabel] == "1"
            entry.agent.isCloseProtected = CloseProtection.isProtected(summary.labels)

            if summary.hasLatestOrdinal {
                entry.ordinal = max(entry.ordinal ?? summary.latestOrdinal, summary.latestOrdinal)
            }

            let admitted = refreshStatus || !existed || statusSnapshotAdmits(entry, summary)
            if admitted {
                entry.agent.status = summary.status
                entry.displayState = summary.displayState
                entry.waitingOn = summary.waitingOn
                entry.agent.message = summary.displayMsg
                entry.exited =
                    summary.status == "exited" || summary.displayState == "exited"
                refreshDisplay(&entry)
                if summary.hasLatestOrdinal {
                    let latest = summary.latestOrdinal
                    entry.statusThrough = max(entry.statusThrough ?? latest, latest)
                }
            }

            if summary.hasCostUsd && costSnapshotAdmits(entry, summary) {
                entry.agent.costUSD = summary.costUsd
                if summary.hasLatestOrdinal {
                    entry.costThrough = summary.latestOrdinal
                }
            }

            entries[id] = entry
        }
        for id in entries.keys where !listed.contains(id) {
            entries.removeValue(forKey: id)
        }
    }

    private func statusSnapshotAdmits(_ entry: Entry, _ summary: Rafiki_V1_ChildSummary) -> Bool {
        guard let through = entry.statusThrough else { return true }
        return summary.hasLatestOrdinal && summary.latestOrdinal >= through
    }

    private func costSnapshotAdmits(_ entry: Entry, _ summary: Rafiki_V1_ChildSummary) -> Bool {
        guard let through = entry.costThrough else { return true }
        return summary.hasLatestOrdinal && summary.latestOrdinal >= through
    }

    private func makeEntry(
        id: String, name: String = "", kind: String = "", parentID: String? = nil,
        status: String = ""
    ) -> Entry {
        var entry = Entry(
            agent: Agent(
                id: id, name: name, model: "", kind: kind, cwd: "", parentID: parentID,
                isNative: false, status: status, display: .idle, waitingOn: "", message: "",
                costUSD: nil),
            displayState: "", waitingOn: "", exited: status == "exited", statusThrough: nil,
            costThrough: nil, contextThrough: nil, ordinal: nil)
        refreshDisplay(&entry)
        return entry
    }

    // MARK: - Folding

    private func statusAdmits(_ entry: inout Entry, _ event: Rafiki_V1_Event) -> Bool {
        guard event.hasOrdinal else { return true }
        if let through = entry.statusThrough, event.ordinal <= through { return false }
        entry.statusThrough = event.ordinal
        return true
    }

    private func refreshDisplay(_ entry: inout Entry) {
        entry.agent.display = Self.display(
            status: entry.agent.status, displayState: entry.displayState, exited: entry.exited)
        entry.agent.waitingOn = entry.agent.display == .waiting ? entry.waitingOn : ""
    }

    private static func display(status: String, displayState: String, exited: Bool) -> Agent.Display {
        if exited || status == "exited" { return .exited }
        switch displayState {
        case "working": return .working
        case "waiting": return .waiting
        case "failed": return .failed
        case "idle": return .idle
        case "exited": return .exited
        default:
            return status.isEmpty || status == "idle" ? .idle : .working
        }
    }

    private func parentID(_ raw: String) -> String? {
        raw.isEmpty ? nil : raw
    }

    // MARK: - Order and structure

    private func tree() -> (roots: [String], children: [String: [String]]) {
        var inCycle: Set<String> = []
        for start in entries.keys {
            var path: [String] = []
            var seen: [String: Int] = [:]
            var current: String? = start
            while let id = current, entries[id] != nil {
                if let first = seen[id] {
                    inCycle.formUnion(path[first...])
                    break
                }
                seen[id] = path.count
                path.append(id)
                current = entries[id]?.agent.parentID
            }
        }

        var children: [String: [String]] = [:]
        var roots: [String] = []
        for (id, entry) in entries {
            if let parent = entry.agent.parentID, parent != id, entries[parent] != nil,
                !inCycle.contains(id)
            {
                children[parent, default: []].append(id)
            } else {
                roots.append(id)
            }
        }

        // An exited agent goes last, unless something below it still runs.
        func isFinished(_ id: String) -> Bool {
            entries[id]!.agent.display == .exited && (children[id] ?? []).allSatisfy(isFinished)
        }
        let finished = Set(roots.filter(isFinished))
        roots.sort {
            let left = finished.contains($0)
            if left != finished.contains($1) { return !left }
            return topBefore(entries[$0]!.agent, entries[$1]!.agent)
        }
        for (parent, ids) in children {
            children[parent] = ids.sorted {
                belowBefore(entries[$0]!.agent, entries[$1]!.agent)
            }
        }
        return (roots, children)
    }

    private func topBefore(_ lhs: Agent, _ rhs: Agent) -> Bool {
        let order = lhs.title.localizedStandardCompare(rhs.title)
        if order != .orderedSame { return order == .orderedAscending }
        return lhs.id < rhs.id
    }

    private func belowBefore(_ lhs: Agent, _ rhs: Agent) -> Bool {
        let left = rank(lhs)
        let right = rank(rhs)
        if left != right { return left < right }
        return topBefore(lhs, rhs)
    }

    private func rank(_ agent: Agent) -> Int {
        switch agent.display {
        case .exited: return 5
        case .working: return 1
        case .waiting: return agent.needsOperator ? 0 : 2
        case .failed: return 3
        case .idle: return 4
        }
    }
}
