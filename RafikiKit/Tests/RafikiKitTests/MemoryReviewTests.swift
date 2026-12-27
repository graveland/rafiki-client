import Foundation
import RafikiSDK
import Testing

@testable import RafikiKit

@Suite @MainActor struct MemoryReviewTests {
    private nonisolated static func item(
        _ id: String, live: String = "", pending: String = "text", deletes: Bool = false,
        generation: Int64 = 1
    ) -> Rafiki_V1_PendingMemory {
        .with {
            $0.id = id
            $0.path = "user.auto-load.\(id)"
            $0.liveBody = live
            $0.pendingBody = pending
            $0.pendingDelete = deletes
            $0.reviewGeneration = generation
            $0.liveSha256 = MemoryReview.sha256(live)
            $0.pendingSha256 = MemoryReview.sha256(pending)
        }
    }

    private func review(_ server: StubServer) throws -> MemoryReview {
        try MemoryReview(client: RafikiClient(baseURL: server.url, token: nil))
    }

    @Test func pagesAndCounts() async throws {
        let server = try await StubServer { request in
            let ask = try request.message(Rafiki_V1_ListPendingMemoriesRequest.self)
            return try .unary(
                Rafiki_V1_ListPendingMemoriesResponse.with {
                    $0.pending = [Self.item(ask.pageToken.isEmpty ? "a" : "b")]
                    $0.nextPageToken = ask.pageToken.isEmpty ? "next" : ""
                })
        }
        let review = try review(server)
        #expect(review.badge == nil && !review.isLoaded)
        await review.load()
        #expect(review.badge == "1+" && review.isLoaded)
        await review.loadMore()
        #expect(review.items.map(\.id) == ["a", "b"] && review.badge == "2" && !review.hasMore)
    }

    @Test func aDecisionIsBoundToTheTextsThatWereShown() async throws {
        let server = try await StubServer { request in
            request.method == "ApproveMemory"
                ? try .unary(Rafiki_V1_ApproveMemoryResponse())
                : try .unary(Rafiki_V1_ListPendingMemoriesResponse())
        }
        let review = try review(server)
        let item = Self.item("a", live: "old", pending: "new", generation: 7)
        #expect(await review.decide(item, approve: true) == .decided)
        let sent = try server.requests[0].message(Rafiki_V1_ApproveMemoryRequest.self)
        #expect(sent.id == "a" && sent.expectReviewGeneration == 7)
        #expect(sent.expectLiveSha256 == item.liveSha256 && sent.expectPendingSha256 == item.pendingSha256)
        #expect(server.requests.map(\.method) == ["ApproveMemory", "ListPendingMemories"])
    }

    @Test func textThatDoesNotMatchItsChecksumIsNotDecided() async throws {
        let server = try await StubServer { _ in try .unary(Rafiki_V1_ListPendingMemoriesResponse()) }
        let review = try review(server)
        var item = Self.item("a")
        item.pendingBody = "other"
        #expect(await review.decide(item, approve: true) != .decided)
        #expect(server.requests.isEmpty)
    }

    @Test func aRefusedDecisionIsNotRepeatedAndTheListIsReadAgain() async throws {
        let server = try await StubServer { request in
            request.method == "RejectMemory"
                ? try .error(503, code: "unavailable")
                : try .unary(
                    Rafiki_V1_ListPendingMemoriesResponse.with {
                        $0.pending = [Self.item("a", pending: "newer", generation: 2)]
                    })
        }
        let review = try review(server)
        let old = Self.item("a")
        #expect(await review.decide(old, approve: false) != .decided)
        #expect(server.requests.map(\.method) == ["RejectMemory", "ListPendingMemories"])
        #expect(review.newer(than: old)?.pendingBody == "newer")
        #expect(review.newer(than: review.items[0]) == nil)
    }

    private func lines(_ item: Rafiki_V1_PendingMemory) -> [String] {
        MemoryDiff(item).lines.map { line in
            let sign =
                switch line.kind {
                case .same: " "
                case .removed: "-"
                case .added: "+"
                }
            return sign + line.text.plain
        }
    }

    @Test func diffs() {
        let edit = Self.item("a", live: "one\ntwo\nthree\nfour\n", pending: "one\n2\nthree\nfour\nfive\n")
        #expect(MemoryDiff(edit).change == .edit)
        #expect(lines(edit) == [" one", "-two", "+2", " three", " four", "+five"])

        let new = Self.item("a", pending: "one\ntwo")
        #expect(MemoryDiff(new).change == .new && lines(new) == ["+one", "+two"])

        let deletion = Self.item("a", live: "one\n", pending: "", deletes: true)
        #expect(MemoryDiff(deletion).change == .deletion && lines(deletion) == ["-one"])

        #expect(MemoryDiff(Self.item("a", live: "x", pending: "x")).change == .none)
        #expect(
            lines(Self.item("a", live: "x", pending: "x\n")) == ["-x\u{27E8}no line end\u{27E9}", "+x"])
    }

    @Test func textsThatOnlyLookAlikeDiffer() {
        let item = Self.item("a", live: "caf\u{E9}", pending: "cafe\u{301}")
        let diff = MemoryDiff(item)
        #expect(item.liveBody == item.pendingBody)
        #expect(diff.change == .edit && diff.lines.count == 2 && diff.hiddenInProposal == 1)
        #expect(MemoryDiff(Self.item("a", live: "a\r\nb", pending: "a\nb")).lines.count == 3)
    }

    @Test func hiddenCharactersAreSpelledOut() {
        let text = VisibleText("a\u{200B}b\r\u{1B}[1m \u{A0}\u{202E}\u{E0041}\tc")
        #expect(
            text.plain
                == "a\u{27E8}U+200B\u{27E9}b\u{27E8}CR\u{27E9}\u{27E8}ESC\u{27E9}[1m \u{27E8}U+00A0\u{27E9}\u{27E8}U+202E\u{27E9}\u{27E8}U+E0041\u{27E9}\tc"
        )
        #expect(text.hidden == 6)
        // Text that imitates a mark shows that it is not one, and hides nothing.
        let fake = VisibleText("\u{27E8}CR\u{27E9}")
        #expect(fake.plain == "\u{27E8}U+27E8\u{27E9}CR\u{27E9}" && fake.hidden == 0)
        #expect(VisibleText("Plain, \u{E9}t\u{E9} \u{1F9A6}.").pieces.count == 1)
    }
}
