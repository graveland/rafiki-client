import Foundation
import RafikiSDK
import SwiftProtobuf
import Testing

@testable import RafikiKit

@Suite struct PendingWorkTests {
    private let start = Date(timeIntervalSince1970: 1_798_316_400)

    private func call(_ id: String, _ tool: String, _ input: [String: Any]) -> Rafiki_V1_Event {
        .with {
            $0.ts = Google_Protobuf_Timestamp(date: start)
            $0.assistantMessage.content = [
                .with {
                    $0.toolUse.id = id
                    $0.toolUse.name = tool
                    $0.toolUse.inputJson = String(
                        decoding: try! JSONSerialization.data(withJSONObject: input), as: UTF8.self)
                }
            ]
        }
    }

    private func result(_ id: String, _ text: String, isError: Bool = false) -> Rafiki_V1_Event {
        .with {
            $0.userMessage.content = [
                .with {
                    $0.toolResult.toolUseID = id
                    $0.toolResult.isError = isError
                    $0.toolResult.content = [.with { $0.text.text = text }]
                }
            ]
        }
    }

    private func notice(_ text: String, kind: String = "jobs") -> Rafiki_V1_Event {
        .with {
            $0.userMessage.injected = [
                .with {
                    $0.injectedKind = kind
                    $0.text.text = text
                }
            ]
        }
    }

    private let moved =
        "[dev] [still running after 49.9s; moved to the background as job a1b2; killed if still "
        + "running after 1h0m0s]\nstarted background job ffff\n"

    @Test func aJobIsMatchedToTheCallThatStartedIt() throws {
        let events = [
            call("t1", "mcp__rafiki__Bash", ["command": "make check", "executor": "dev"]),
            result("t1", moved),
            call("t2", "Bash", ["command": "sleep 9", "run_in_background": true]),
            result("t2", "started background job c3d4; read it with bash_output {\"handle\":\"c3d4\"}"),
            call("t3", "bash_start", ["command": "tail -f x"]),
            result("t3", "Started background job e5f6\nYou will be notified when it finishes"),
            call("t4", "Bash", ["command": "ls"]), result("t4", "a\nmoved to the background as job 99\n"),
        ]
        let jobs = PendingWork.jobs(in: events, now: start)
        #expect(jobs.map(\.id) == ["a1b2", "c3d4", "e5f6"])
        #expect(jobs.map(\.text) == ["make check", "sleep 9", "tail -f x"])
        let first = try #require(jobs.first)
        #expect(first.executor == "dev" && first.callID == "t1" && first.startedAt == start)
        #expect(jobs[1].executor == nil)
        #expect(PendingWork.schedules(in: events, now: start).isEmpty)
    }

    @Test(arguments: [
        "background job a1b2 (make check) on dev finished with exit code 0. Read what it printed",
        "background job 77 (x) finished with exit code 1.\nbackground job a1b2 (make check) is no longer on its executor",
    ])
    func aNoticeEndsTheJob(text: String) {
        let begun = [call("t1", "Bash", ["command": "make check"]), result("t1", moved)]
        #expect(PendingWork.jobs(in: begun + [notice(text)], now: start).isEmpty)
        #expect(PendingWork.jobs(in: begun + [notice(text, kind: "message")], now: start).count == 1)
        #expect(
            PendingWork.jobs(in: begun + [notice("background job a1b (x) finished")], now: start).count == 1)
    }

    @Test func aJobPastItsLimitHasEnded() {
        let limited = [call("t1", "Bash", ["command": "make check"]), result("t1", moved)]
        #expect(PendingWork.jobs(in: limited, now: start + 3599).count == 1)
        #expect(PendingWork.jobs(in: limited, now: start + 3601).isEmpty)
        let short = [
            call("t1", "Bash", ["command": "x"]),
            result("t1", moved.replacingOccurrences(of: "1h0m0s", with: "2m30s")),
        ]
        #expect(PendingWork.jobs(in: short, now: start + 149).count == 1)
        #expect(PendingWork.jobs(in: short, now: start + 151).isEmpty)
        let unlimited = [
            call("t1", "bash_start", ["command": "x"]), result("t1", "Started background job e5\nYou"),
        ]
        #expect(PendingWork.jobs(in: unlimited, now: start + 1e6).count == 1)
    }

    @Test func readingOrKillingAJobEndsIt() {
        let begun = [call("t1", "Bash", ["command": "make check"]), result("t1", moved)]
        func after(_ tool: String, _ text: String, isError: Bool = false) -> Int {
            PendingWork.jobs(
                in: begun + [call("t2", tool, ["handle": "a1b2"]), result("t2", text, isError: isError)],
                now: start
            ).count
        }
        #expect(after("bash_output", "[dev] Job a1b2 is still running.\nJob a1b2 finished") == 1)
        #expect(after("bash_output", "[dev] Job a1b2 finished with exit code 0.\nok") == 0)
        #expect(after("bash_output", "no such job \"a1b2\"") == 0)
        #expect(after("bash_kill", "Killed job a1b2 and everything it spawned.") == 0)
        #expect(after("bash_kill", "unreachable", isError: true) == 1)
    }

    @Test func schedulesAreFoundUntilTheyFireOrEnd() {
        let wake = "wakeup s_1 scheduled for 2026-12-26T14:30:00-06:00"
        let cron =
            "scheduled s_2: \"0 9 * * *\" in America/Edmonton, next fire 2026-12-26T14:25:00-06:00, recurring"
        let events = [
            call("t1", "ScheduleWakeup", ["prompt": "old", "delaySeconds": 60]),
            result("t1", "wakeup s_0 scheduled for 2026-12-26T14:29:00-06:00"),
            call("t2", "mcp__rafiki__ScheduleWakeup", ["prompt": "look again", "delaySeconds": 600]),
            result("t2", wake),
            call("t3", "CronCreate", ["cron": "0 9 * * *", "prompt": "daily"]), result("t3", cron),
        ]
        let now = PendingWork.schedules(in: events, now: start)
        #expect(now.map(\.id) == ["s_1", "s_2"])
        #expect(now.map(\.text) == ["look again", "daily"])
        #expect(now.map(\.kind) == [.wakeup, .cron("0 9 * * *")])
        #expect(now[0].firesAt == start.addingTimeInterval(600))
        // The wakeup is over an hour later, and the cron job goes on.
        #expect(PendingWork.schedules(in: events, now: start + 3600).map(\.id) == ["s_2"])
        let ended =
            events + [
                call("t4", "CronDelete", ["id": "s_2"]), result("t4", "deleted s_2"),
                call("t5", "ScheduleWakeup", ["stop": true]), result("t5", "wakeup cancelled"),
            ]
        #expect(PendingWork.schedules(in: ended, now: start).isEmpty)
    }

    @Test func aJumpLaysOutTheRowItGoesTo() {
        let ids = (0..<200).map(String.init)
        var window = TranscriptWindow()
        #expect(window.start(in: ids) == 120)
        let near = window.reveal("150", in: ids)
        #expect(near && window.start(in: ids) == 120)
        let far = window.reveal("40", in: ids)
        #expect(far && window.start(in: ids) == 35)
        let gone = window.reveal("gone", in: ids)
        #expect(!gone)
    }
}
