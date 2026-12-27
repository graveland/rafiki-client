import Foundation
import RafikiSDK
import SwiftProtobuf
import Testing

@testable import RafikiKit

@Suite struct TranscriptFormatTests {
    private func textBlock(_ text: String, index: Int32 = 0) -> Rafiki_V1_ContentBlock {
        Rafiki_V1_ContentBlock.with { block in
            block.index = index
            block.text = Rafiki_V1_TextBlock.with { $0.text = text }
        }
    }

    private func imageBlock(_ data: Data, index: Int32 = 0) -> Rafiki_V1_ContentBlock {
        Rafiki_V1_ContentBlock.with { block in
            block.index = index
            block.image = Rafiki_V1_ImageBlock.with { image in
                image.mediaType = "image/png"
                image.data = data
            }
        }
    }

    @Test func theToolSummaryFollowsTheKeyOrder() {
        #expect(
            TranscriptFormat.toolSummary(
                #"{"description":"desc","pattern":"*.swift","command":"ls -l","path":"/x"}"#)
                == "ls -l")
        #expect(
            TranscriptFormat.toolSummary(#"{"file_path":"/a.swift","path":"/b.swift"}"#) == "/a.swift")
        #expect(TranscriptFormat.toolSummary(#"{"command":5,"path":"/b.swift"}"#) == "/b.swift")
        #expect(TranscriptFormat.toolSummary(#"{"query":"  two\nlines "}"#) == "two lines")
        #expect(TranscriptFormat.toolSummary(#"{"url":"","pattern":"*.md"}"#) == "*.md")
        #expect(TranscriptFormat.toolSummary("{}") == "")
        #expect(TranscriptFormat.toolSummary("not json") == "")
        #expect(TranscriptFormat.toolSummary("") == "")
    }

    @Test func onlyTheClockHasNoRow() {
        #expect(!TranscriptFormat.isShown(injectedKind: "clock"))
        #expect(TranscriptFormat.isShown(injectedKind: "jobs"))
        #expect(TranscriptFormat.isShown(injectedKind: nil))
    }

    @Test func theSystemTitleIsTheKindOrFirstLine() {
        #expect(TranscriptFormat.systemTitle(injectedKind: "monitor", text: "x\ny") == "monitor")
        #expect(TranscriptFormat.systemTitle(injectedKind: "", text: "First line\nsecond") == "First line")
        #expect(TranscriptFormat.systemTitle(injectedKind: nil, text: "  spaced  \nnext") == "spaced")
        #expect(TranscriptFormat.systemTitle(injectedKind: nil, text: "\nrest") == "System")
        #expect(TranscriptFormat.systemTitle(injectedKind: nil, text: "   ") == "System")
    }

    @Test func durationsAreReadable() {
        #expect(TranscriptFormat.durationText(.milliseconds(340)) == "340ms")
        #expect(TranscriptFormat.durationText(.milliseconds(999)) == "999ms")
        #expect(TranscriptFormat.durationText(.seconds(1)) == "1.0s")
        #expect(TranscriptFormat.durationText(.milliseconds(1260)) == "1.3s")
        #expect(TranscriptFormat.durationText(.seconds(65)) == "1m 5s")
        #expect(TranscriptFormat.durationText(.seconds(125)) == "2m 5s")
    }

    @Test func jsonIsIndentedAndSorted() throws {
        let pretty = TranscriptFormat.prettyJSON(#"{"b":"x","a":1}"#)
        #expect(pretty.hasPrefix("{\n"))
        let a = try #require(pretty.range(of: #""a""#))
        let b = try #require(pretty.range(of: #""b""#))
        #expect(a.lowerBound < b.lowerBound)
        #expect(pretty.contains("\n  "))
        #expect(TranscriptFormat.prettyJSON("not json") == "not json")
    }

    @Test func resultTextAndImagesComeFromTheirBlocks() {
        let image = Data([1, 2, 3])
        let content = [
            textBlock("first"),
            imageBlock(Data(), index: 1),
            imageBlock(image, index: 2),
            textBlock("second", index: 3),
        ]
        #expect(TranscriptFormat.resultText(content) == "first\nsecond")
        #expect(TranscriptFormat.imageData(content) == [image])
        #expect(TranscriptFormat.resultText([]) == "")
        #expect(TranscriptFormat.imageData([]).isEmpty)
    }

    @Test func stopShowsForWorkPartialOrRunningTools() {
        #expect(
            TranscriptFormat.showsStop(
                isReadOnly: false, isWorking: false, lastBlockIsPartial: false, anyToolRunning: false)
                == false)
        #expect(
            TranscriptFormat.showsStop(
                isReadOnly: false, isWorking: true, lastBlockIsPartial: false, anyToolRunning: false))
        #expect(
            TranscriptFormat.showsStop(
                isReadOnly: false, isWorking: false, lastBlockIsPartial: true, anyToolRunning: false))
        #expect(
            TranscriptFormat.showsStop(
                isReadOnly: false, isWorking: false, lastBlockIsPartial: false, anyToolRunning: true))
        #expect(
            TranscriptFormat.showsStop(
                isReadOnly: true, isWorking: true, lastBlockIsPartial: true, anyToolRunning: true) == false)
    }

    @Test func cacheKeysSeparateChildren() {
        let a = TranscriptFormat.cacheKey(childID: "child-a", blockID: "partial")
        let b = TranscriptFormat.cacheKey(childID: "child-b", blockID: "partial")
        #expect(a != b)
        #expect(TranscriptFormat.cacheKey(childID: "child-a", blockID: "partial") == a)
        #expect(a.contains("child-a"))
        #expect(a.contains("partial"))
    }

    @Test func theBottomChangeKeyIgnoresOlderBlocks() {
        let before = TranscriptFormat.bottomChangeKey(
            blockID: "b", text: "one", thinking: "", toolCallCount: 0)
        let after = TranscriptFormat.bottomChangeKey(
            blockID: "b", text: "one more", thinking: "", toolCallCount: 0)
        let same = TranscriptFormat.bottomChangeKey(blockID: "b", text: "one", thinking: "", toolCallCount: 0)
        #expect(before == same)
        #expect(before != after)
        #expect(
            TranscriptFormat.bottomChangeKey(blockID: "b", text: "one", thinking: "", toolCallCount: 1)
                != before)
    }

    @Test func aPartialParseWaitsBetweenParses() {
        let start = ContinuousClock.now
        var throttle = PartialParseThrottle()
        #expect(throttle.wait(from: start) == nil)
        throttle.parsed(at: start)
        #expect(throttle.wait(from: start + .milliseconds(30)) == .milliseconds(70))
        #expect(throttle.wait(from: start + .milliseconds(100)) == nil)
        #expect(throttle.wait(from: start + .seconds(1)) == nil)
        throttle.parsed(at: start + .milliseconds(200))
        #expect(throttle.wait(from: start + .milliseconds(250)) == .milliseconds(50))
        #expect(throttle.wait(from: start + .milliseconds(300)) == nil)
    }

    @Test func theActivityNamesWhatRuns() {
        func activity(
            compacting: Bool = false, _ tools: [String] = [], text: String = "", thinking: String = ""
        ) -> String {
            TranscriptFormat.activity(
                isCompacting: compacting, openTools: tools, text: text, thinking: thinking)
        }
        #expect(activity() == "Working")
        #expect(activity(thinking: "hm") == "Thinking")
        #expect(activity(text: "a", thinking: "hm") == "Writing")
        #expect(activity(["mcp__rafiki__Bash"], text: "a") == "Running Bash")
        #expect(activity(["Read", "Grep"]) == "Running 2 tools")
        #expect(activity(compacting: true, ["Read"]) == "Compacting the conversation")
        let batch = TranscriptFormat.activity(
            isCompacting: false, openTools: ["mcp__rafiki__Bash", "mcp__rafiki__Read"], queued: 1,
            text: "", thinking: "")
        #expect(batch == "Running Bash, 1 queued")
    }
}
