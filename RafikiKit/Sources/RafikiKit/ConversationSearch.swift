import Foundation
import Observation
import RafikiSDK
import SwiftProtobuf

/// Where to open a conversation.
public struct ConversationTarget: Identifiable, Hashable, Sendable {
    public let conversationID: String
    public let title: String
    /// The agent that owns the conversation, when it is known.
    public var childID: String?
    /// What a new agent can continue this conversation from, or nil when the daemon cannot fork it.
    public var fork: ForkSource?
    /// The first message of the passage that matched, or nil to open at the end.
    public var ordinal: Int32?
    /// The last message of that passage, and what was searched for: a passage is many messages,
    /// and few of them have the words.
    public var lastOrdinal: Int32?
    public var query = ""
    /// When the match was indexed, which is not before it was written.
    public var indexedAt: Date?

    public var id: String { "\(conversationID)/\(ordinal ?? -1)" }

    public init(
        conversationID: String, title: String, childID: String? = nil, fork: ForkSource? = nil,
        ordinal: Int32? = nil, lastOrdinal: Int32? = nil, query: String = "",
        indexedAt: Date? = nil
    ) {
        self.conversationID = conversationID
        self.title = title
        self.childID = childID
        self.fork = fork
        self.ordinal = ordinal
        self.lastOrdinal = lastOrdinal
        self.query = query
        self.indexedAt = indexedAt
    }
}

/// One conversation in the list that is shown while nothing is searched for.
public struct ConversationRow: Identifiable, Equatable, Sendable {
    public enum State: Sendable { case open, exited, closed, noAgent }

    public let id: String
    public let title: String
    public let model: String
    public let state: State
    public let lastActivity: Date?
    public let costUSD: Double
    public let childCount: Int
    public let childID: String?
    /// Whether this is a side conversation of its agent. The daemon forks an agent's main one.
    public let isThread: Bool
    public var depth = 0
    private let kind: String

    static let unnamed = "Unnamed conversation"

    public var fork: ForkSource? {
        guard let childID, !isThread, kind != "script" else { return nil }
        return ForkSource(childID: childID, title: title, model: model)
    }

    public var target: ConversationTarget {
        ConversationTarget(conversationID: id, title: title, childID: childID, fork: fork)
    }

    /// `parent` is the agent of the conversation above this one.
    init(_ row: Rafiki_V1_ConversationListing, parent: String?) {
        id = row.id
        title = [row.childName, row.name].first { !$0.isEmpty } ?? Self.unnamed
        model = row.model
        switch row.state {
        case .open: state = .open
        case .exited: state = .exited
        case .closed: state = .closed
        default: state = .noAgent
        }
        lastActivity = row.hasLastActivity ? row.lastActivity.date : nil
        costUSD = row.costUsd
        childCount = Int(row.childCount)
        childID = row.childID.isEmpty ? nil : row.childID
        isThread = childID != nil && childID == parent
        kind = row.kind
    }

    /// The rows of a listing that holds the conversations above each row too.
    static func rows(_ listed: [Rafiki_V1_ConversationListing]) -> [ConversationRow] {
        let agents = Dictionary(listed.map { ($0.id, $0.childID) }) { first, _ in first }
        return listed.map { ConversationRow($0, parent: agents[$0.parentConversationID]) }
    }
}

/// One conversation with the passages that match.
public struct ConversationMatch: Identifiable, Equatable, Sendable {
    public struct Passage: Identifiable, Equatable, Sendable {
        public let id: String
        public let text: String
        public let target: ConversationTarget
    }

    public let id: String
    public let title: String
    /// What the conversation was about, when it has a summary.
    public let subject: String
    public let repo: String
    public let date: Date?
    public let passages: [Passage]
    public let row: ConversationRow?

    /// Groups the hits by conversation, in the order of each one's best hit.
    static func group(
        _ hits: [Rafiki_V1_RecallHit], rows: [String: ConversationRow], query: String
    ) -> [ConversationMatch] {
        var order: [String] = []
        var byID: [String: [Rafiki_V1_RecallHit]] = [:]
        for hit in hits where !hit.conversationID.isEmpty {
            if byID[hit.conversationID] == nil { order.append(hit.conversationID) }
            byID[hit.conversationID, default: []].append(hit)
        }
        return order.map { id in
            let hits = byID[id] ?? []
            let row = rows[id]
            let subject = hits.lazy.map(\.title).first { !$0.isEmpty } ?? ""
            let name = hits.lazy.map(\.conversationName).first { !$0.isEmpty }
            let title = row?.title ?? name ?? (subject.isEmpty ? ConversationRow.unnamed : subject)
            return ConversationMatch(
                id: id, title: title, subject: subject == title ? "" : subject,
                repo: hits.first?.repo ?? "",
                date: row?.lastActivity ?? hits.filter(\.hasWhen).map(\.when.date).max(),
                passages: hits.map { hit in
                    // A summary covers the whole conversation, so it has no place to open at.
                    let isPassage = hit.source == "window"
                    return Passage(
                        id: hit.id, text: SearchText.readable(hit.snippet),
                        target: ConversationTarget(
                            conversationID: id, title: title, childID: row?.childID,
                            fork: row?.fork,
                            ordinal: isPassage ? hit.ordinalFrom : nil,
                            lastOrdinal: isPassage ? hit.ordinalTo : nil, query: query,
                            indexedAt: isPassage && hit.hasWhen ? hit.when.date : nil))
                },
                row: row)
        }
    }
}

/// The parts of a passage that contain a searched word, for marking them.
public enum SearchText {
    /// A passage without the clock lines and tags that rafiki puts around what it tells an agent.
    /// A passage starts anywhere, so the start of a clock line can be cut off.
    static func readable(_ text: String) -> String {
        text
            .replacing(/\[?\w* ?\d{4}-\d\d-\d\dT[\d:.]+(Z|[+-]\d\d:\d\d)(, [\w\/]+)?\]\s*/, with: "")
            .replacing(/<\/?rafiki-event[^>]*>\s*/, with: "")
    }

    /// How many of the searched words are in the text.
    static func score(_ text: String, for query: String) -> Int {
        query.split(whereSeparator: \.isWhitespace)
            .count { !matches(of: String($0), in: text).isEmpty }
    }

    public static func matches(of query: String, in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        for word in query.split(whereSeparator: \.isWhitespace) where word.count > 1 {
            var from = text.startIndex
            while let range = text.range(
                of: word, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex)
            {
                found.append(range)
                from = range.upperBound
            }
        }
        return found
    }
}

/// Browses and searches every conversation of a server, whatever became of its agent.
@MainActor @Observable
public final class ConversationSearch {
    public enum Filter: String, CaseIterable, Sendable { case all, open, finished }
    public enum Order: String, CaseIterable, Sendable { case best, newest }

    public var query = ""
    public var filter = Filter.all
    public var order = Order.best
    public private(set) var isLoading = false
    public private(set) var error: String?
    /// The conversations at the top, and those that an expanded one started below it.
    public private(set) var rows: [ConversationRow] = []
    public private(set) var hasMore = false
    public private(set) var expanded: Set<String> = []
    /// The query that `matches` and `named` answer, or empty while browsing.
    public private(set) var searched = ""
    /// Conversations whose name contains the query.
    public private(set) var named: [ConversationRow] = []

    private var found: [ConversationMatch] = []
    private var cursor = ""
    /// Tells an answer to the last question from one that comes late.
    private var generation = 0
    private let client: RafikiClient

    public init(client: RafikiClient) { self.client = client }

    /// Changes when the list has to be read again.
    public var key: String { "\(trimmed)\n\(trimmed.isEmpty ? filter.rawValue : "")" }

    public var matches: [ConversationMatch] {
        guard order == .newest else { return found }
        return found.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    public func reload() async {
        generation += 1
        let mine = generation
        let query = trimmed
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            if query.isEmpty {
                let page = try await browse()
                guard mine == generation else { return }
                rows = ConversationRow.rows(page.rows)
                cursor = page.nextCursor
                hasMore = !cursor.isEmpty
                expanded = []
                found = []
                named = []
            } else {
                async let recalled = ConversationCalls.recall(client, query)
                async let byName = ConversationCalls.tree(
                    client,
                    .with {
                        $0.sort = .recent
                        $0.nameContains = query
                        $0.limit = 20
                    })
                // Only for the model, cost and agent of a match, so the search works without it.
                async let about = try? ConversationCalls.tree(
                    client,
                    .with {
                        $0.query = query
                        $0.sort = .relevance
                        $0.limit = 100
                    })
                let names = ConversationRow.rows(try await byName)
                let details = ConversationRow.rows(await about ?? [])
                let hits = try await recalled
                guard mine == generation else { return }
                // The parents of a match are among them.
                named = names.filter { !SearchText.matches(of: query, in: $0.title).isEmpty }
                let known = Dictionary((details + names).map { ($0.id, $0) }) { first, _ in first }
                found = ConversationMatch.group(hits, rows: known, query: query)
            }
            searched = query
            error = nil
        } catch {
            guard mine == generation, !(error is CancellationError), !Task.isCancelled else { return }
            self.error = Self.message(error)
        }
    }

    public func loadMore() async {
        guard hasMore, !isLoading, searched.isEmpty else { return }
        let mine = generation
        isLoading = true
        defer { if mine == generation { isLoading = false } }
        do {
            let page = try await browse(after: cursor)
            guard mine == generation else { return }
            // A conversation that was active meanwhile can move, but is not shown twice.
            let held = Set(rows.map(\.id))
            rows += ConversationRow.rows(page.rows).filter { !held.contains($0.id) }
            cursor = page.nextCursor
            hasMore = !cursor.isEmpty
        } catch {
            guard mine == generation, !(error is CancellationError) else { return }
            self.error = Self.message(error)
        }
    }

    /// Shows or hides the conversations that this one started.
    public func toggle(_ id: String) async {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let depth = rows[index].depth
        if expanded.contains(id) {
            let below = rows[(index + 1)...].prefix { $0.depth > depth }
            expanded.subtract(below.map(\.id) + [id])
            rows.removeSubrange((index + 1)..<(index + 1 + below.count))
            return
        }
        let mine = generation
        do {
            let page = try await browse(limit: 200, below: id)
            guard mine == generation, !expanded.contains(id),
                let index = rows.firstIndex(where: { $0.id == id })
            else { return }
            let held = Set(rows.map(\.id))
            let agent = rows[index].childID
            let children = page.rows.map { child in
                var row = ConversationRow(child, parent: agent)
                row.depth = depth + 1
                return row
            }
            rows.insert(contentsOf: children.filter { !held.contains($0.id) }, at: index + 1)
            expanded.insert(id)
        } catch {
            guard mine == generation, !(error is CancellationError) else { return }
            self.error = Self.message(error)
        }
    }

    /// A page of the list that is shown while browsing.
    private func browse(
        limit: Int32 = 50, after cursor: String = "", below parent: String = ""
    ) async throws -> Rafiki_V1_ListConversationsResponse {
        let states: [Rafiki_V1_ConversationState] =
            switch filter {
            case .all: []
            case .open: [.open]
            case .finished: [.exited, .closed, .noAgent]
            }
        return try await ConversationCalls.list(
            client,
            .with {
                $0.sort = .recent
                $0.limit = limit
                $0.cursor = cursor
                $0.parentConversationID = parent
                $0.states = states
            })
    }

    static func message(_ error: any Error) -> String {
        (error as? RafikiError)?.message ?? error.localizedDescription
    }
}

enum ConversationCalls {
    static func list(
        _ client: RafikiClient, _ request: Rafiki_V1_ListConversationsRequest
    ) async throws -> Rafiki_V1_ListConversationsResponse {
        try await client.call { await $0.listConversations(request: request) }
    }

    /// The rows of every level. The daemon lists one level at a time: a match below another
    /// conversation shows as that one, with a count of the matches directly below it.
    static func tree(
        _ client: RafikiClient, _ request: Rafiki_V1_ListConversationsRequest
    ) async throws -> [Rafiki_V1_ConversationListing] {
        var level = try await list(client, request).rows
        var rows = level
        var calls = 0
        while true {
            // Enough for a search, and no flood of calls for a word that is everywhere.
            let parents = level.filter { $0.childCount > 0 }.prefix(20 - calls).map(\.id)
            if parents.isEmpty { return rows }
            calls += parents.count
            level = try await withThrowingTaskGroup(
                of: (Int, [Rafiki_V1_ConversationListing]).self
            ) { group in
                for (index, id) in parents.enumerated() {
                    var below = request
                    below.parentConversationID = id
                    group.addTask { [below] in (index, try await list(client, below).rows) }
                }
                var found: [(Int, [Rafiki_V1_ConversationListing])] = []
                for try await page in group { found.append(page) }
                return found.sorted { $0.0 < $1.0 }.flatMap(\.1)
            }
            rows += level
        }
    }

    static func recall(_ client: RafikiClient, _ query: String) async throws -> [Rafiki_V1_RecallHit] {
        let request = Rafiki_V1_RecallRequest.with {
            $0.query = query
            $0.sources = ["window", "summary"]
            $0.limit = 50
        }
        let response: Rafiki_V1_RecallResponse = try await client.call {
            await $0.recall(request: request)
        }
        return response.hits
    }

    static func history(
        _ client: RafikiClient, _ request: Rafiki_V1_GetHistoryRequest
    ) async throws -> [Rafiki_V1_Event] {
        let response: Rafiki_V1_GetHistoryResponse = try await client.call {
            await $0.getHistory(request: request)
        }
        return response.events
    }
}
