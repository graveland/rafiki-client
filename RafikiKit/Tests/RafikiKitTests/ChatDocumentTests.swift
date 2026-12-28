import Foundation
import Testing

@testable import RafikiKit

@Suite struct ChatDocumentTests {
    private func blocks(_ markdown: String) -> [ChatDocument.Block] {
        guard case .text(let blocks)? = ChatDocument(markdown: markdown).pieces.first else { return [] }
        return blocks
    }

    @Test func everythingButATableIsOneText() {
        let document = ChatDocument(
            markdown: """
                # Title

                Some text.

                - one
                - two

                ```
                let a = 1

                let b = 2
                ```

                > a quote

                ---

                End.
                """)
        #expect(document.pieces.count == 1)
        guard case .text(let blocks)? = document.pieces.first else { return }
        #expect(
            blocks.map(\.kind) == [
                .heading(1), .paragraph, .paragraph, .paragraph, .code, .paragraph, .rule, .paragraph,
            ])
        #expect(blocks.map(\.marker) == [nil, nil, "•", "•", nil, nil, nil, nil])
        #expect(blocks[4].text == "let a = 1\n\nlet b = 2")
        #expect(blocks[5].quotes == 1)
        #expect(blocks[0].gap == 0)
        #expect(blocks[2].isApart)
        #expect(!blocks[3].isApart)
        #expect(blocks[4].isApart)
    }

    @Test func aTableStandsBetweenTwoTexts() {
        let table = "| a | b |\n|---|:-:|\n| 1 | **2** |"
        let document = ChatDocument(markdown: "Before\n\n\(table)\n\nAfter")
        #expect(
            document.pieces == [
                .text([.init(kind: .paragraph, spans: [.init("Before")])]),
                .table(table),
                .text([.init(kind: .paragraph, spans: [.init("After")])]),
            ])
    }

    @Test func aTableInAListOrQuoteKeepsItsRows() {
        let listed = ChatDocument(markdown: "- item\n\n  | a |\n  |---|\n  | 1 |")
        #expect(listed.pieces.last == .table("| a |\n|---|\n| 1 |"))
        let quoted = ChatDocument(markdown: "> | a |\n> |---|\n> | 1 |")
        #expect(quoted.pieces == [.table("| a |\n|---|\n| 1 |")])
    }

    @Test func inlineStylesNest() {
        #expect(
            blocks("a **b *c*** `d` ~~e~~").first?.spans == [
                .init("a "), .init("b ", .bold), .init("c", [.bold, .italic]), .init(" "),
                .init("d", .code), .init(" "), .init("e", .struck),
            ])
    }

    @Test func aSingleNewlineStays() {
        #expect(blocks("one\ntwo").first?.text == "one\ntwo")
    }

    @Test func onlyWebLinksOpen() throws {
        let web = try #require(URL(string: "https://example.com/a"))
        #expect(blocks("[x](https://example.com/a)").first?.spans == [.init("x", link: web)])
        #expect(blocks("see https://example.com/a").first?.spans.last?.link == web)
        #expect(blocks("[x](file:///etc/passwd)").first?.spans == [.init("x")])
    }

    @Test func anImageIsItsNameAndAddress() {
        #expect(
            blocks("![A cat](https://example.com/cat.png)").first?.spans == [
                .init("A cat https://example.com/cat.png", .image)
            ])
    }

    @Test func listsNestAndCount() {
        let list = blocks("9. nine\n10. ten\n    - inner\n\n      more\n- [x] done\n- [ ] open")
        #expect(list.map(\.marker) == ["9.", "10.", "◦", nil, "☑", "☐"])
        #expect(list.map(\.lists) == [[3], [3], [3, 1], [3, 1], [1], [1]])
    }

    @Test func aMarkerWithoutTextIsNotLost() {
        #expect(blocks("- \n- b").map(\.marker) == ["•", "•"])
        let nested = blocks("- - a\n- b")
        #expect(nested.map(\.marker) == ["•", "◦", "•"])
        #expect(nested.map(\.text) == ["", "a", "b"])
        #expect(nested.map(\.lists) == [[1], [1, 1], [1]])
    }

    @Test func anUnfinishedMessageParses() {
        #expect(blocks("```swift\nlet a").map(\.kind) == [.code])
        #expect(ChatDocument(markdown: "").pieces.isEmpty)
        #expect(ChatDocument(markdown: "**half").pieces.count == 1)
    }

    // MARK: - Copying

    private var drawn: NSAttributedString {
        let text = NSMutableAttributedString(string: "Intro")
        text.append(.init(string: "\n", attributes: [.chatCopy: ChatCopy.blockEnd]))
        text.append(.init(string: "\t•\t", attributes: [.chatCopy: ChatCopy.marker("•", depth: 1)]))
        text.append(.init(string: "one\n"))
        text.append(.init(string: "\t2.\t", attributes: [.chatCopy: ChatCopy.marker("2.", depth: 2)]))
        text.append(.init(string: "two"))
        return text
    }

    @Test func aCopyReadsAsMarkdown() {
        let text = drawn
        #expect(
            ChatCopy.text(text, in: NSRange(location: 0, length: text.length))
                == "Intro\n\n- one\n    2. two")
    }

    @Test func aCopyIsExactlyTheSelection() {
        let text = drawn
        #expect(ChatCopy.text(text, in: NSRange(location: 2, length: 2)) == "tr")
        // From inside a marker: only the words.
        #expect(ChatCopy.text(text, in: NSRange(location: 8, length: 4)) == "one")
        #expect(ChatCopy.text(text, in: NSRange(location: 0, length: 0)) == "")
        #expect(ChatCopy.text(text, in: NSRange(location: 0, length: 999)) == "")
    }
}
