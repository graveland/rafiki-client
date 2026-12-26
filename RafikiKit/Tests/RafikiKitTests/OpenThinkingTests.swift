import RafikiKit
import Testing

@Suite struct OpenThinkingTests {
    private let user = OpenThinking.Row(id: "u1", isAssistant: false, isPartial: false)
    private let partial = OpenThinking.Row(id: "partial", isAssistant: true, isPartial: true)

    private func settled(_ id: String) -> OpenThinking.Row {
        OpenThinking.Row(id: id, isAssistant: true, isPartial: false)
    }

    @Test func togglesASettledBox() {
        var open = OpenThinking()
        open.toggle("a1", in: [user, settled("a1")])
        #expect(open.contains("a1"))
        open.toggle("a1", in: [user, settled("a1")])
        #expect(!open.contains("a1"))
    }

    @Test func togglesAStreamedBox() {
        var open = OpenThinking()
        open.toggle("partial", in: [user, partial])
        #expect(open.contains("partial"))
        open.toggle("partial", in: [user, partial])
        #expect(!open.contains("partial"))
    }

    @Test func staysOpenWhenTheBlockSettles() {
        var open = OpenThinking()
        open.toggle("partial", in: [user, partial])
        open.rowsChanged([user, settled("a1")])
        #expect(open.contains("a1"))
        #expect(!open.contains("partial"))
    }

    @Test func theNextStreamedBlockStartsClosed() {
        var open = OpenThinking()
        open.toggle("partial", in: [user, partial])
        open.rowsChanged([user, settled("a1"), partial])
        #expect(open.contains("a1"))
        #expect(!open.contains("partial"))
    }

    @Test func survivesAStreamThatDropsAndResumes() {
        var open = OpenThinking()
        open.toggle("partial", in: [user, partial])
        open.rowsChanged([user])
        open.rowsChanged([user, partial])
        #expect(open.contains("partial"))
        open.rowsChanged([user, settled("a1")])
        #expect(open.contains("a1"))
    }

    @Test func settlesAsTheFirstBlock() {
        var open = OpenThinking()
        open.toggle("partial", in: [partial])
        open.rowsChanged([settled("a1")])
        #expect(open.contains("a1"))
    }

    @Test func forgetsAStreamedBoxWhoseTranscriptWasReplaced() {
        var open = OpenThinking()
        open.toggle("partial", in: [user, partial])
        open.rowsChanged([settled("b1"), partial])
        #expect(!open.contains("partial"))
        #expect(!open.contains("b1"))
    }
}
