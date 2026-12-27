import Foundation
import SwiftProtobuf
import Testing

@testable import RafikiKit
@testable import RafikiSDK

@Suite struct ToolProgressTests {
    private func event(_ seconds: Double, _ change: (inout Rafiki_V1_Event) -> Void) -> Rafiki_V1_Event {
        .with {
            $0.childID = "c"
            $0.ts = Google_Protobuf_Timestamp(date: Date(timeIntervalSince1970: seconds))
            change(&$0)
        }
    }

    /// Four calls that start together at 0 and end at `ends`.
    private func calls(_ tool: String, ends: [Double]) -> [ToolCall] {
        var transcript = Transcript(held: [
            event(0) { event in
                event.assistantMessage.content = (0..<4).map { index in
                    .with {
                        $0.toolUse.id = "t\(index)"
                        $0.toolUse.name = tool
                    }
                }
            }
        ])
        for index in 0..<4 {
            transcript.apply(event(0) { $0.toolExecutionStart.toolUseID = "t\(index)" })
        }
        for (index, end) in ends.enumerated() {
            transcript.apply(event(end) { $0.toolExecutionEnd.toolUseID = "t\(index)" })
        }
        return transcript.blocks[0].toolCalls
    }

    @Test func mcpCallsRunOneAfterTheOther() {
        let progress = ToolProgress.of(calls("mcp__rafiki__Bash", ends: [47, 97]))
        #expect(progress.map(\.isQueued) == [false, false, false, true])
        #expect(progress.map(\.duration) == [.seconds(47), .seconds(50), nil, nil])
        let done = ToolProgress.of(calls("mcp__rafiki__Bash", ends: [47, 97, 147, 147.028]))
        #expect(done.allSatisfy { !$0.isQueued })
        #expect(done.last?.duration == .milliseconds(28))
        #expect(
            ToolProgress.of(calls("mcp__rafiki__Bash", ends: [])).map(\.isQueued) == [
                false, true, true, true,
            ])
    }

    @Test func otherCallsRunTogether() {
        let progress = ToolProgress.of(calls("bash", ends: [47]))
        #expect(progress.allSatisfy { !$0.isQueued })
        #expect(progress[0].duration == .seconds(47))
    }

    @Test func aCallThatWasNotSeenLiveHasNoTime() {
        let call = ToolProgress.of(
            Transcript(held: [
                event(0) { $0.assistantMessage.content = [.with { $0.toolUse.name = "mcp__a__b" }] }
            ]).blocks[0].toolCalls)
        #expect(call.count == 1 && call[0].duration == nil && !call[0].isQueued)
    }
}
