import Foundation
import RafikiSDK
import SwiftProtobuf
import Testing

@testable import RafikiKit

@Suite @MainActor struct ConversationSearchTests {
    private nonisolated static func listing(
        _ id: String, _ name: String, children: Int32 = 0, state: Rafiki_V1_ConversationState = .closed
    ) -> Rafiki_V1_ConversationListing {
        .with {
            $0.id = id
            $0.name = name
            $0.childCount = children
            $0.state = state
            $0.childID = "c_\(id)"
            $0.model = "m"
        }
    }

    private nonisolated static func hit(
        _ id: String, _ conversation: String, _ source: String = "window", at when: TimeInterval = 0,
        ordinal: Int32 = 0, title: String = ""
    ) -> Rafiki_V1_RecallHit {
        .with {
            $0.id = id
            $0.source = source
            $0.conversationID = conversation
            $0.conversationName = "name \(conversation)"
            $0.snippet = "text \(id)"
            $0.ordinalFrom = ordinal
            $0.title = title
            $0.when = Google_Protobuf_Timestamp(date: Date(timeIntervalSince1970: when))
        }
    }

    @Test func browsingPagesAndOpensTheConversationsBelowOne() async throws {
        let server = try await StubServer { request in
            let list = try request.message(Rafiki_V1_ListConversationsRequest.self)
            return try .unary(
                Rafiki_V1_ListConversationsResponse.with {
                    if list.parentConversationID == "a" {
                        $0.rows = [Self.listing("a1", "child")]
                    } else if list.cursor.isEmpty {
                        $0.rows = [Self.listing("a", "first", children: 1), Self.listing("b", "second")]
                        $0.nextCursor = "next"
                    } else {
                        // The row that moved meanwhile comes again.
                        $0.rows = [Self.listing("b", "second"), Self.listing("c", "third")]
                    }
                })
        }
        let search = try ConversationSearch(client: RafikiClient(baseURL: server.url, token: nil))
        search.filter = .open
        await search.reload()
        #expect(search.rows.map(\.id) == ["a", "b"] && search.hasMore)
        #expect(
            try server.requests[0].message(Rafiki_V1_ListConversationsRequest.self).states == [.open])
        await search.loadMore()
        #expect(search.rows.map(\.id) == ["a", "b", "c"] && !search.hasMore)
        await search.toggle("a")
        #expect(search.rows.map(\.id) == ["a", "a1", "b", "c"])
        #expect(search.rows[1].depth == 1 && search.expanded == ["a"])
        await search.toggle("a")
        #expect(search.rows.map(\.id) == ["a", "b", "c"] && search.expanded.isEmpty)
    }

    @Test func aSearchGroupsPassagesAndAddsWhatTheListKnows() async throws {
        let server = try await StubServer { request in
            if request.method == "Recall" {
                return try .unary(
                    Rafiki_V1_RecallResponse.with {
                        $0.hits = [
                            Self.hit("w:1", "x", at: 10, ordinal: 7), Self.hit("w:2", "y", at: 20),
                            Self.hit("s:3", "x", "summary", at: 5, title: "About ships"),
                        ]
                    })
            }
            let list = try request.message(Rafiki_V1_ListConversationsRequest.self)
            return try .unary(
                Rafiki_V1_ListConversationsResponse.with {
                    if list.nameContains.isEmpty {
                        $0.rows = [Self.listing("x", "The ship")]
                    } else if list.parentConversationID.isEmpty {
                        $0.rows = [Self.listing("p", "parent", children: 1), Self.listing("q", "Ship it")]
                    } else {
                        $0.rows = [Self.listing("p1", "The ship below")]
                    }
                })
        }
        let search = try ConversationSearch(client: RafikiClient(baseURL: server.url, token: nil))
        search.query = " ship "
        search.filter = .open
        await search.reload()
        #expect(search.searched == "ship" && search.error == nil)
        #expect(search.named.map(\.id) == ["q", "p1"])
        #expect(search.matches.map(\.id) == ["x", "y"])
        let first = try #require(search.matches.first)
        #expect(first.title == "The ship" && first.subject == "About ships")
        #expect(first.passages.map(\.target.ordinal) == [7, nil])
        #expect(first.passages[0].target.childID == "c_x")
        #expect(search.matches[1].title == "name y" && search.matches[1].row == nil)
        search.order = .newest
        #expect(search.matches.map(\.id) == ["y", "x"])
        // The filter is for browsing, and the list is read without it.
        #expect(
            try server.requests.filter { $0.method == "ListConversations" }.allSatisfy {
                try $0.message(Rafiki_V1_ListConversationsRequest.self).states.isEmpty
            })
    }

    @Test func onlyAnAgentsMainConversationCanBeForked() {
        var thread = Self.listing("t", "thread")
        thread.parentConversationID = "a"
        thread.childID = "c_a"
        var child = Self.listing("b", "child")
        child.parentConversationID = "a"
        var script = Self.listing("s", "script")
        script.kind = "script"
        var none = Self.listing("n", "none")
        none.childID = ""
        let rows = ConversationRow.rows([Self.listing("a", "main"), thread, child, script, none])
        #expect(rows.map { $0.fork?.childID } == ["c_a", nil, "c_b", nil, nil])
        #expect(rows[0].fork?.title == "main" && rows[0].fork?.model == "m")
    }

    @Test func aFailureKeepsWhatIsShown() async throws {
        let server = try await StubServer { request in
            request.method == "Recall"
                ? try .error(400, code: "failed_precondition")
                : try .unary(Rafiki_V1_ListConversationsResponse())
        }
        let search = try ConversationSearch(client: RafikiClient(baseURL: server.url, token: nil))
        search.query = "ship"
        await search.reload()
        #expect(search.error != nil && search.searched.isEmpty && !search.isLoading)
    }

    @Test func aPassageIsShownWithoutWhatRafikiPutsAroundIt() {
        #expect(
            SearchText.readable(
                "ow 2026-12-27T12:00:02-06:00] <rafiki-event source=\"jobs\"> job done </rafiki-event>")
                == "job done ")
        #expect(
            SearchText.readable("user: [now 2026-12-27T12:00:02Z, America/Edmonton] go")
                == "user: go")
        #expect(SearchText.readable("a [note] on 2026-12-27") == "a [note] on 2026-12-27")
    }

    @Test func markedWords() {
        let text = "The Ship ships a café"
        let found = SearchText.matches(of: "ship CAFE a", in: text).map { String(text[$0]) }
        #expect(found == ["Ship", "ship", "café"])
    }
}

@Suite @MainActor struct ConversationReaderTests {
    /// Message n of a conversation, one a second.
    private nonisolated static func message(_ n: Int, ordinal: Int? = nil) -> Rafiki_V1_Event {
        .with {
            $0.ordinal = Int32(ordinal ?? n)
            $0.ts = Google_Protobuf_Timestamp(seconds: Int64(1000 + n), nanos: 0)
            $0.userMessage.content = [.with { $0.text.text = "message \(n)" }]
        }
    }

    /// Answers GetHistory for a conversation of `count` messages.
    private func server(_ count: Int) async throws -> StubServer {
        try await StubServer { request in
            let ask = try request.message(Rafiki_V1_GetHistoryRequest.self)
            var events = (0..<count).map { Self.message($0) }
            if ask.hasAfterOrdinal { events.removeAll { $0.ordinal <= ask.afterOrdinal } }
            if ask.hasBefore { events.removeAll { $0.ts.seconds >= ask.before.seconds } }
            if ask.hasLimit { events = Array(events.suffix(Int(ask.limit))) }
            return try .unary(Rafiki_V1_GetHistoryResponse.with { $0.events = events })
        }
    }

    private func reader(_ server: StubServer, ordinal: Int32?, indexed: Double? = nil) throws
        -> ConversationReader
    {
        try ConversationReader(
            client: RafikiClient(baseURL: server.url, token: nil),
            target: ConversationTarget(
                conversationID: "x", title: "x", ordinal: ordinal,
                indexedAt: indexed.map(Date.init(timeIntervalSince1970:))))
    }

    @Test func opensAroundTheMatchAndReadsBothWays() async throws {
        let server = try await server(1000)
        // Indexed long after message 450 was written, so its page is not the first one read.
        let reader = try reader(server, ordinal: 450, indexed: 1700)
        await reader.open()
        #expect(reader.error == nil)
        #expect(reader.blocks.first { $0.id == reader.matchID }?.text == "message 450")
        #expect(reader.hasOlder && reader.hasNewer)
        #expect(reader.blocks.last?.text == "message 759")
        let count = reader.blocks.count
        try await reader.loadOlder()
        #expect(reader.blocks.count == count + 200)
        await reader.loadNewer()
        #expect(reader.blocks.last?.text == "message 999" && !reader.hasNewer)
        #expect(reader.blocks.map(\.text) == (160..<1000).map { "message \($0)" })
    }

    @Test func withoutAMatchItOpensAtTheEnd() async throws {
        let server = try await server(30)
        let reader = try reader(server, ordinal: nil)
        await reader.open()
        #expect(reader.blocks.count == 30 && reader.matchID == nil)
        #expect(!reader.hasOlder && !reader.hasNewer)
    }

    @Test func opensAtTheMessageOfThePassageWithTheWords() {
        let events = (0..<20).map { Self.message($0) }
        let blocks = Transcript(held: events).blocks
        func opened(_ query: String) -> String? {
            let target = ConversationTarget(
                conversationID: "x", title: "x", ordinal: 5, lastOrdinal: 15, query: query)
            let id = ConversationReader.match(target, in: events, blocks: blocks)
            return blocks.first { $0.id == id }?.text
        }
        #expect(opened("12") == "message 12")
        #expect(opened("message 11") == "message 11")
        // Not one of these words is in the passage: it was found by its meaning.
        #expect(opened("18") == "message 5" && opened("nothing") == "message 5")
    }

    @Test func aForkStartsAfterTheChosenMessage() async throws {
        let server = try await server(450)
        let reader = try ConversationReader(
            client: RafikiClient(baseURL: server.url, token: nil),
            target: ConversationTarget(
                conversationID: "x", title: "x", fork: ForkSource(childID: "c", title: "x", model: "")))
        await reader.open()
        let block = try #require(reader.blocks.first { $0.text == "message 440" })
        let fork = try #require(try await reader.forkPoint(at: block.id))
        #expect(fork.cursor == "m:440" && fork.childID == "c")
        #expect(reader.blocks.count == 450 && !reader.hasOlder)
        #expect(try await reader.forkPoint(at: "nothing") == nil)
    }

    @Test func aMessageWhoseOrdinalIsBorrowedCannotBeForkedAt() async throws {
        let events = [0, 1, 0, 1, 2].enumerated().map { Self.message($0.offset, ordinal: $0.element) }
        let server = try await StubServer { _ in
            try .unary(Rafiki_V1_GetHistoryResponse.with { $0.events = events })
        }
        let reader = try ConversationReader(
            client: RafikiClient(baseURL: server.url, token: nil),
            target: ConversationTarget(
                conversationID: "x", title: "x", fork: ForkSource(childID: "c", title: "x", model: "")))
        await reader.open()
        #expect(reader.blocks.count == 5)
        var cursors: [String?] = []
        for block in reader.blocks { cursors.append(try await reader.forkPoint(at: block.id)?.cursor) }
        #expect(cursors == ["m:0", "m:1", nil, nil, "m:2"])
    }

    @Test func aBorrowedMessageWithAHigherOrdinalIsNotTheMatch() {
        let events = [Self.message(0, ordinal: 90), Self.message(1, ordinal: 0), Self.message(2, ordinal: 1)]
        let blocks = Transcript(held: events).blocks
        let id = ConversationReader.row(of: 1, in: events, blocks: blocks)
        #expect(blocks.first { $0.id == id }?.text == "message 2")
    }
}
