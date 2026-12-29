import Foundation
import RafikiSDK

public enum TaskState: String, Sendable, CaseIterable {
    case pending
    case inProgress = "in_progress"
    case blocked, completed, failed, orphaned, dropped

    /// Whether there is still something to do.
    public var isOpen: Bool {
        switch self {
        case .pending, .inProgress, .blocked, .orphaned: true
        case .completed, .failed, .dropped: false
        }
    }

    /// Whether a task that waits for this one can start, with the rule of rafiki's `Frontier`
    /// (`pkg/tasksdb/postgres.go`).
    var releases: Bool { self == .completed || self == .dropped }
}

/// One task of a list.
public struct TaskEntry: Identifiable, Hashable, Sendable {
    public let scope: String
    /// The number of the task in its list, "2.1" for the first task below the second.
    public let handle: String
    public let text: String
    /// The text while somebody works on it.
    public let activeText: String
    public let state: TaskState
    /// Who has it: the ID of an agent, or "user:" and a name.
    public let assignee: String
    public let dropReason: String
    public let name: String
    /// The numbers of the tasks that have to end first.
    public let waitsFor: [String]
    public let metadata: [String: String]

    public var id: String { "\(scope) \(handle)" }
    public var depth: Int { handle.count { $0 == "." } }

    public init(_ row: Rafiki_V1_TaskRow) {
        scope = row.scope
        handle = row.handle
        text = row.content
        activeText = row.activeForm
        state = TaskState(rawValue: row.status) ?? .pending
        assignee = row.assignee
        dropReason = row.dropReason
        name = row.name
        waitsFor = row.blockedBy.sorted(by: TaskList.comesBefore)
        metadata = row.metadata
    }
}

/// The agents of the server, to say who works on a task.
public struct TaskPeople: Sendable {
    let tree: AgentTree
    /// Whether the server has answered, so that an agent that is not in the tree is gone.
    let isComplete: Bool

    public init(tree: AgentTree, isComplete: Bool) {
        self.tree = tree
        self.isComplete = isComplete
    }

    public func agent(_ id: String) -> Agent? { tree.agent(id) }
}

/// Who has a task.
public enum TaskOwner: Equatable, Sendable {
    case nobody
    case person(String)
    case agent(Agent)
    /// An agent that is closed, or that this app has not heard of yet.
    case unknownAgent(id: String, isGone: Bool)

    public init(_ task: TaskEntry, people: TaskPeople) {
        if task.assignee.isEmpty {
            self = .nobody
        } else if task.assignee.hasPrefix("user:") {
            self = .person(String(task.assignee.dropFirst(5)))
        } else if let agent = people.agent(task.assignee) {
            self = .agent(agent)
        } else {
            self = .unknownAgent(id: task.assignee, isGone: people.isComplete)
        }
    }
}

/// Where a task stands, which its state alone does not say: a task that an agent was started for
/// stays "pending" until somebody changes it.
public enum TaskStanding: Equatable, Sendable {
    case ready, waiting, assigned, inProgress
    /// Blocked by something that is not a task of the list, as its agent said.
    case blocked
    /// The task is open and the one who had it does not work on it any more.
    case abandoned
    case completed, failed, dropped

    public var label: String {
        switch self {
        case .ready: "Ready to start"
        case .waiting: "Waiting for other tasks"
        case .assigned: "Assigned"
        case .inProgress: "In progress"
        case .blocked: "Blocked"
        case .abandoned: "Still open, but nobody works on it"
        case .completed: "Completed"
        case .failed: "Failed"
        case .dropped: "Dropped"
        }
    }

    public var symbol: String {
        switch self {
        case .ready: "circle"
        case .waiting: "hourglass"
        case .assigned: "person.circle"
        case .inProgress: "play.circle.fill"
        case .blocked: "minus.circle.fill"
        case .abandoned: "flag.circle.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .dropped: "circle.slash"
        }
    }

    public var needsAttention: Bool { self == .blocked || self == .abandoned || self == .failed }
}

/// The tasks of one ledger in the order of their numbers.
public struct TaskList: Equatable, Sendable {
    public let scope: String
    public let tasks: [TaskEntry]
    private let index: [String: Int]

    public init(scope: String, rows: [Rafiki_V1_TaskRow]) {
        self.scope = scope
        // A server that does not know the selector answers with the tasks of other lists.
        tasks = rows.filter { $0.scope == scope }.map(TaskEntry.init)
            .sorted { Self.comesBefore($0.handle, $1.handle) }
        index = Dictionary(tasks.enumerated().map { ($1.handle, $0) }) { first, _ in first }
    }

    public subscript(handle: String) -> TaskEntry? { index[handle].map { tasks[$0] } }

    static func comesBefore(_ a: String, _ b: String) -> Bool {
        let a = a.split(separator: ".").map { Int($0) ?? 0 }
        let b = b.split(separator: ".").map { Int($0) ?? 0 }
        return a.lexicographicallyPrecedes(b)
    }

    public var open: [TaskEntry] { tasks.filter(\.state.isOpen) }
    public var finished: [TaskEntry] { tasks.filter { !$0.state.isOpen } }

    public var completedCount: Int { tasks.count { $0.state == .completed } }
    /// Without the ones that somebody decided not to do.
    public var plannedCount: Int { tasks.count { $0.state != .dropped } }

    /// The tasks that have to end before this one can start, the finished ones included.
    public func blockers(of task: TaskEntry) -> [TaskEntry] { task.waitsFor.compactMap { self[$0] } }

    /// The tasks that wait for this one.
    public func waiting(for task: TaskEntry) -> [TaskEntry] {
        tasks.filter { $0.waitsFor.contains(task.handle) }
    }

    /// The task that an agent was started for: the last one it got, an open one before a finished one.
    public func task(givenTo agent: String) -> TaskEntry? {
        open.last { $0.assignee == agent } ?? finished.last { $0.assignee == agent }
    }

    public func standing(of task: TaskEntry, people: TaskPeople) -> TaskStanding {
        switch task.state {
        case .completed: return .completed
        case .failed: return .failed
        case .dropped: return .dropped
        case .blocked: return .blocked
        case .orphaned: return .abandoned
        case .pending, .inProgress: break
        }
        if hasStopped(TaskOwner(task, people: people)) { return .abandoned }
        if task.state == .inProgress { return .inProgress }
        if blockers(of: task).contains(where: { !$0.state.releases }) { return .waiting }
        return task.assignee.isEmpty ? .ready : .assigned
    }

    /// An agent that is idle has ended the work it was started for. One that took a task of a
    /// shared list by itself can come back to it.
    private func hasStopped(_ owner: TaskOwner) -> Bool {
        switch owner {
        case .nobody, .person: return false
        case .unknownAgent(_, let isGone): return isGone
        case .agent(let agent):
            switch agent.display {
            case .exited, .failed: return true
            case .idle: return agent.parentID != nil && agent.parentID == TaskLedger.agentID(scope)
            case .working, .waiting: return false
            }
        }
    }

    /// The task that says best what goes on now.
    public func current(people: TaskPeople) -> TaskEntry? {
        let open = open
        func first(_ standing: TaskStanding) -> TaskEntry? {
            // A task with others below it is only their heading.
            let found = open.filter { self.standing(of: $0, people: people) == standing }
            return found.first { task in !open.contains { $0.handle.hasPrefix(task.handle + ".") } }
                ?? found.first
        }
        return first(.inProgress) ?? first(.assigned) ?? first(.abandoned) ?? first(.ready) ?? open.first
    }

    /// The line above the message box. Nil when nothing is left to do.
    public func summary(people: TaskPeople) -> String? {
        guard let task = current(people: people) else { return nil }
        let text = task.state == .inProgress && !task.activeText.isEmpty ? task.activeText : task.text
        return "Tasks \(completedCount) of \(plannedCount) \u{00B7} \(text)"
    }
}

/// One list of tasks without its tasks.
public struct TaskLedger: Identifiable, Equatable, Sendable {
    public let scope: String
    public let counts: [TaskState: Int]

    public var id: String { scope }

    public init(_ row: Rafiki_V1_LedgerRow) {
        scope = row.scope
        counts = Dictionary(
            row.counts.compactMap { key, value in TaskState(rawValue: key).map { ($0, Int(value)) } }
        ) { $0 + $1 }
    }

    public var openCount: Int { counts.reduce(0) { $0 + ($1.key.isOpen ? $1.value : 0) } }
    public var completedCount: Int { counts[.completed] ?? 0 }
    public var plannedCount: Int { counts.reduce(0) { $0 + ($1.key == .dropped ? 0 : $1.value) } }

    /// The list that an agent keeps for its own work.
    public static func scope(ofAgent id: String) -> String { "child.\(id)" }

    /// The agent that the list belongs to, if it is not a shared one.
    public static func agentID(_ scope: String) -> String? {
        let parts = scope.split(separator: ".", maxSplits: 1)
        return parts.count == 2 && parts[0] == "child" ? String(parts[1]) : nil
    }

    public var agentID: String? { Self.agentID(scope) }

    /// Tasks from before lists had names, by the conversation they were made in.
    private var conversationID: String? {
        scope.hasPrefix("unmapped.") ? String(scope.dropFirst("unmapped.".count)) : nil
    }

    public var isShared: Bool { agentID == nil && conversationID == nil }

    /// What to call the list. `names` are those of closed agents.
    public func title(people: TaskPeople, names: [String: String] = [:]) -> String {
        if let agentID {
            if let agent = people.agent(agentID) { return agent.title }
            if let name = names[agentID], !name.isEmpty { return name }
            return "Closed agent"
        }
        if conversationID != nil { return "Conversation" }
        return scope.hasPrefix("projects.") ? String(scope.dropFirst("projects.".count)) : scope
    }

    /// When its agent or conversation began. The IDs of both start with the time.
    public var startedAt: Date? {
        if let agentID { return Self.date(ulid: agentID.dropFirst(2)) }
        guard let conversationID,
            let milliseconds = UInt64(conversationID.filter { $0 != "-" }.prefix(12), radix: 16)
        else { return nil }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }

    private static func date(ulid: Substring) -> Date? {
        guard ulid.count == 26 else { return nil }
        let digits = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        var milliseconds: UInt64 = 0
        for character in ulid.prefix(10) {
            guard let digit = digits.firstIndex(of: character) else { return nil }
            milliseconds = milliseconds << 5 | UInt64(digit)
        }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }
}

/// What the view of all tasks shows.
public enum TaskOverview {
    public enum Filter: String, CaseIterable, Sendable {
        case all, ready, waiting, inProgress, attention

        public var label: String {
            switch self {
            case .all: "All lists"
            case .ready: "Ready to start"
            case .waiting: "Waiting"
            case .inProgress: "In progress"
            case .attention: "Needs attention"
            }
        }

        func admits(_ standing: TaskStanding) -> Bool {
            switch self {
            case .all: true
            case .ready: standing == .ready
            case .waiting: standing == .waiting
            case .inProgress: standing == .inProgress || standing == .assigned
            case .attention: standing.needsAttention
            }
        }
    }

    /// A list with the tasks in it that were asked for.
    public struct Match: Identifiable, Equatable, Sendable {
        public let ledger: TaskLedger
        public let tasks: [TaskEntry]
        public var id: String { ledger.scope }
    }

    /// Splits the lists in those that matter now, which are the shared ones and those of running
    /// agents with something left to do, and the old ones, the newest first.
    public static func split(
        _ ledgers: [TaskLedger], people: TaskPeople
    ) -> (current: [TaskLedger], old: [TaskLedger]) {
        var current: [TaskLedger] = []
        var old: [TaskLedger] = []
        for ledger in ledgers {
            let isLive = ledger.agentID.flatMap { people.agent($0) }.map { $0.display != .exited } ?? false
            if ledger.isShared || isLive && ledger.openCount > 0 {
                current.append(ledger)
            } else {
                old.append(ledger)
            }
        }
        current.sort {
            if $0.isShared != $1.isShared { return $0.isShared }
            if ($0.openCount > 0) != ($1.openCount > 0) { return $0.openCount > 0 }
            return $0.title(people: people)
                .localizedStandardCompare($1.title(people: people)) == .orderedAscending
        }
        old.sort { ($0.startedAt ?? .distantPast, $0.scope) > ($1.startedAt ?? .distantPast, $1.scope) }
        return (current, old)
    }

    /// The tasks with every searched word in their text, name or number that pass the filter.
    public static func matches(
        in ledgers: [TaskLedger], lists: [String: TaskList], query: String, filter: Filter,
        people: TaskPeople
    ) -> [Match] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return ledgers.compactMap { ledger in
            guard let list = lists[ledger.scope] else { return nil }
            let tasks = list.tasks.filter { task in
                let isFound = words.allSatisfy { word in
                    task.handle == word || task.name.localizedStandardContains(word)
                        || task.text.localizedStandardContains(word)
                }
                guard isFound else { return false }
                return filter == .all || filter.admits(list.standing(of: task, people: people))
            }
            return tasks.isEmpty ? nil : Match(ledger: ledger, tasks: tasks)
        }
    }
}
