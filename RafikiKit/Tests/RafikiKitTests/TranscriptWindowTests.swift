import RafikiKit
import Testing

@Suite struct TranscriptWindowTests {
    private let page = TranscriptWindow.page

    private func ids(_ range: Range<Int>) -> [String] { range.map { "m\($0)" } }

    @Test func itOpensAtTheNewestRows() {
        var window = TranscriptWindow()
        #expect(window.start(in: []) == 0)
        #expect(window.start(in: ids(0..<10)) == 0)
        #expect(window.start(in: ids(0..<300)) == 300 - page)
        window.rowsChanged(ids(0..<300), following: true)
        #expect(window.start(in: ids(0..<301)) == 300 - page)
    }

    @Test func olderRowsComeAPageAtATime() {
        var window = TranscriptWindow()
        let rows = ids(0..<(page + 100))
        window.rowsChanged(rows, following: true)
        let more1 = window.showOlder(rows)
        #expect(more1)
        #expect(window.start(in: rows) == 100 - page)
        let more2 = window.showOlder(rows)
        #expect(more2)
        #expect(window.start(in: rows) == 0)
        let more3 = window.showOlder(rows)
        #expect(!more3)
        // A page the daemon sent stays above until it is asked for.
        let longer = ids(-200..<(page + 100))
        #expect(window.start(in: longer) == 200)
        let more4 = window.showOlder(longer)
        #expect(more4)
    }

    @Test func theFirstRowStaysWhileReadingFurtherUp() {
        var window = TranscriptWindow()
        window.rowsChanged(ids(0..<100), following: true)
        window.rowsChanged(ids(0..<900), following: false)
        #expect(window.start(in: ids(0..<900)) == 100 - page)
        window.rowsChanged(ids(0..<900), following: true)
        #expect(window.start(in: ids(0..<900)) == 900 - page)
    }

    @Test func aReplacedTranscriptStartsOver() {
        var window = TranscriptWindow()
        window.rowsChanged(ids(0..<100), following: true)
        #expect(window.start(in: ids(1000..<1200)) == 200 - page)
        // A short cached copy grows to a full page.
        window = TranscriptWindow()
        window.rowsChanged(ids(95..<100), following: true)
        window.rowsChanged(ids(0..<100), following: true)
        #expect(window.start(in: ids(0..<100)) == 100 - page)
    }
}
