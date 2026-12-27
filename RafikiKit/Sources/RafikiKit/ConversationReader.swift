import Foundation
import Observation
import RafikiSDK
import SwiftProtobuf

/// Reads one stored conversation, from around a match or from its end. It follows nothing: an
/// agent that still works is opened as an agent.
@MainActor @Observable
public final class ConversationReader {
    static let page: Int32 = 200
    /// How many messages before the match are read with it.
    static let lead: Int32 = 10

    public let target: ConversationTarget
    public private(set) var blocks: [TranscriptBlock] = []
    public private(set) var hasOlder = false
    public private(set) var hasNewer = false
    public private(set) var isLoading = false
    /// Whether it was read for the first time, with the row of the match.
    public private(set) var isOpen = false
    public private(set) var error: String?
    /// The row of the match, once it is read.
    public private(set) var matchID: String?

    private var events: [Rafiki_V1_Event] = []
    private let client: RafikiClient

    public init(client: RafikiClient, target: ConversationTarget) {
        self.client = client
        self.target = target
    }

    public func open() async {
        guard events.isEmpty, !isLoading else { return }
        await load {
            guard let ordinal = target.ordinal else {
                try await readOlder(before: nil)
                return
            }
            // A minute, for clocks that disagree.
            try await readOlder(before: target.indexedAt?.addingTimeInterval(60))
            if events.isEmpty { try await readOlder(before: nil) }
            while hasOlder, let first = events.first(where: \.hasOrdinal)?.ordinal,
                first > max(0, ordinal - Self.lead)
            {
                try await readOlder(before: oldest)
            }
            hasNewer = try await !history(limit: 1, after: newest).isEmpty
        }
        matchID = Self.match(target, in: events, blocks: blocks)
        isOpen = error == nil
    }

    public func loadOlder() async throws {
        guard hasOlder, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        try await readOlder(before: oldest)
        blocks = Transcript(held: events).blocks
    }

    /// Reads everything after what is held.
    public func loadNewer() async {
        guard hasNewer, !isLoading else { return }
        await load {
            events += try await history(after: newest)
            hasNewer = false
        }
    }

    /// The first row of the passage that has the most of the searched words. A passage can match by
    /// its meaning, without any of them, and is then shown from its start.
    static func match(
        _ target: ConversationTarget, in events: [Rafiki_V1_Event], blocks: [TranscriptBlock]
    ) -> String? {
        guard let first = target.ordinal,
            let start = row(of: first, in: events, blocks: blocks)
        else { return nil }
        let end = target.lastOrdinal.flatMap { row(of: $0, in: events, blocks: blocks) } ?? start
        guard let from = blocks.firstIndex(where: { $0.id == start }),
            let to = blocks.firstIndex(where: { $0.id == end }), from <= to
        else { return start }
        var best = (id: start, score: 0)
        for block in blocks[from...to] where TranscriptFormat.isShown(injectedKind: block.injectedKind) {
            let score = SearchText.score(block.text, for: target.query)
            if score > best.score { best = (block.id, score) }
        }
        return best.id
    }

    /// Whether a new agent can start after this row: an answer that waits for no tool.
    public nonisolated static func canFork(at block: TranscriptBlock) -> Bool {
        block.kind == .assistant && !block.isPartial && block.toolCalls.isEmpty
    }

    /// Where a fork after this row starts, or nil when the daemon would take another message for it.
    ///
    /// The daemon takes the first message with an ordinal, and a conversation that is a fork itself
    /// borrows messages whose ordinals its own ones repeat. So this reads the conversation up to its
    /// start first.
    public func forkPoint(at blockID: String) async throws -> ForkSource? {
        guard var fork = target.fork else { return nil }
        while hasOlder {
            let count = events.count
            try await readOlder(before: oldest)
            if events.count == count { break }
        }
        blocks = Transcript(held: events).blocks
        guard let index = Self.event(of: blockID, in: events), events[index].hasOrdinal,
            events.firstIndex(where: { $0.hasOrdinal && $0.ordinal == events[index].ordinal }) == index
        else { return nil }
        fork.cursor = "m:\(events[index].ordinal)"
        return fork
    }

    /// The event that made a row: the last one of the shortest start that has the row.
    static func event(of blockID: String, in events: [Rafiki_V1_Event]) -> Int? {
        func has(_ count: Int) -> Bool {
            Transcript(held: Array(events[..<count])).blocks.contains { $0.id == blockID }
        }
        guard has(events.count) else { return nil }
        var (without, with) = (0, events.count)
        while with - without > 1 {
            let middle = (without + with) / 2
            if has(middle) { with = middle } else { without = middle }
        }
        return with - 1
    }

    /// The id of the row that shows the message with this ordinal, or the next one that has a row.
    ///
    /// A fork borrows older messages, whose ordinals can be higher than its own, so the search
    /// goes back from the end.
    static func row(
        of ordinal: Int32, in events: [Rafiki_V1_Event], blocks: [TranscriptBlock]
    ) -> String? {
        var index = events.endIndex
        while index > events.startIndex {
            let event = events[index - 1]
            if event.hasOrdinal, event.ordinal < ordinal { break }
            index -= 1
        }
        let above = Transcript(held: Array(events[..<index])).blocks.count
        return above < blocks.count ? blocks[above].id : blocks.last?.id
    }

    private var oldest: Date? { events.first.flatMap { $0.hasTs ? $0.ts.date : nil } }
    private var newest: Int32 { events.last(where: \.hasOrdinal)?.ordinal ?? -1 }

    private func load(_ read: () async throws -> Void) async {
        isLoading = true
        defer { isLoading = false }
        do {
            try await read()
            error = nil
        } catch {
            if !(error is CancellationError) { self.error = ConversationSearch.message(error) }
        }
        blocks = Transcript(held: events).blocks
    }

    private func readOlder(before: Date?) async throws {
        let bound = events.first.flatMap { $0.hasTs ? $0.ts : nil }
        let page = try await history(
            limit: Self.page, before: bound ?? before.map(Google_Protobuf_Timestamp.init(date:)))
        events = page + events
        // Without a time there is no way to ask for what comes before.
        hasOlder = page.count >= Int(Self.page) && page.first?.hasTs == true
    }

    private func history(
        limit: Int32? = nil, before: Google_Protobuf_Timestamp? = nil, after: Int32? = nil
    ) async throws -> [Rafiki_V1_Event] {
        let id = target.conversationID
        return try await ConversationCalls.history(
            client,
            .with {
                $0.conversationID = id
                if let limit { $0.limit = limit }
                if let before { $0.before = before }
                if let after { $0.afterOrdinal = after }
            })
    }
}
