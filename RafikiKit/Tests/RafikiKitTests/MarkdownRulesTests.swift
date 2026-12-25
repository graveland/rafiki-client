import Foundation
import Testing

@testable import RafikiKit

@Suite struct MarkdownRulesTests {
    @Test func onlyWebLinksOpen() {
        let allowed = ["http://example.com", "https://example.com/a?b=c", "HTTPS://EXAMPLE.COM"]
        for text in allowed {
            #expect(MarkdownRules.allowsLink(URL(string: text)!), "\(text)")
        }
        let refused = [
            "file:///etc/passwd", "ftp://example.com", "javascript:alert(1)",
            "mailto:operator@example.com", "rafiki://child", "example.com", "/relative/path",
        ]
        for text in refused {
            #expect(!MarkdownRules.allowsLink(URL(string: text) ?? URL(string: "file:///x")!), "\(text)")
        }
    }

    @Test func hardBreaksInsertAfterSingleNewlines() {
        #expect(MarkdownRules.hardBreaks("one\ntwo") == "one  \ntwo")
        #expect(
            MarkdownRules.hardBreaks("one\ntwo\nthree")
                == "one  \ntwo  \nthree")
        #expect(MarkdownRules.hardBreaks("single line") == "single line")
    }

    @Test func hardBreaksSkipBlankAndAlreadyBrokenLines() {
        #expect(MarkdownRules.hardBreaks("one\n\ntwo") == "one\n\ntwo")
        #expect(MarkdownRules.hardBreaks("one  \ntwo") == "one  \ntwo")
        #expect(MarkdownRules.hardBreaks("one\\\ntwo") == "one\\\ntwo")
        #expect(MarkdownRules.hardBreaks("\ntwo") == "\ntwo")
    }

    @Test func hardBreaksSkipFencesAndTables() {
        let fenced = "```\ncode\nline two\n```"
        #expect(MarkdownRules.hardBreaks(fenced) == fenced)
        let table = "| a | b |\n| c | d |"
        #expect(MarkdownRules.hardBreaks(table) == table)
        #expect(MarkdownRules.hardBreaks("```\ncode\n```\ntext\nmore") == "```\ncode\n```\ntext  \nmore")
    }
}
