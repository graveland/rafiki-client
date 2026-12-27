import Testing

@testable import RafikiKit

@Suite struct ToolOutcomeTests {
    private func outcome(
        _ result: String, tool: String = "mcp__rafiki__Bash", isError: Bool = false
    ) -> ToolOutcome {
        ToolOutcome(
            tool: tool, isRunning: false, isQueued: false, hasEnded: false, isAwaited: false,
            isError: isError, result: result)
    }

    @Test func aCommandThatFailedIsNotAFailedCall() {
        #expect(outcome("[greyshift] out\n\nexit status 1\n") == .commandFailed("exit 1"))
        #expect(outcome("[greyshift] \nexit status 128\n") == .commandFailed("exit 128"))
        #expect(outcome("[greyshift] exit status 2") == .commandFailed("exit 2"))
        #expect(outcome("signal: killed\n") == .commandFailed("killed"))
        #expect(
            outcome("x\n[bash: command timed out after 2m0s and was killed]\n")
                == .commandFailed("timed out"))
        #expect(outcome("Exit code 7\nno such file", tool: "Bash", isError: true) == .commandFailed("exit 7"))
        #expect(outcome("this agent can reach 3 executors", isError: true) == .callFailed)
        #expect(outcome("", isError: true) == .callFailed)
    }

    @Test func aCommandThatWorkedOrStillRuns() {
        #expect(outcome("") == .succeeded)
        #expect(outcome("[greyshift] done\n") == .succeeded)
        #expect(outcome("exit status 1\nthen it went on") == .succeeded)
        #expect(
            outcome("[greyshift] [still running after 50s; moved to the background as job a]") == .background)
    }

    @Test func aCallWithoutAResultRunsOnlyWhileItIsAwaited() {
        func open(
            running: Bool = false, queued: Bool = false, ended: Bool = false, awaited: Bool = false,
            error: Bool = false
        ) -> ToolOutcome {
            ToolOutcome(
                tool: "bash", isRunning: running, isQueued: queued, hasEnded: ended,
                isAwaited: awaited, isError: error, result: nil)
        }
        #expect(open(running: true) == .running)
        #expect(open(awaited: true) == .running)
        #expect(open() == .unfinished)
        #expect(open(queued: true) == .unfinished)
        #expect(open(running: true, queued: true, awaited: true) == .queued)
        #expect(open(ended: true, awaited: true) == .succeeded)
        #expect(open(ended: true, awaited: true, error: true) == .callFailed)
    }

    @Test func jobOutputCarriesTheJobsCode() {
        let tool = "mcp__rafiki__bash_output"
        #expect(outcome("[dev] Job ab finished with exit code 0.\nok", tool: tool) == .succeeded)
        #expect(outcome("Job ab finished with exit code 3.\nno", tool: tool) == .commandFailed("exit 3"))
        #expect(outcome("Job ab is still running.\nhm", tool: tool) == .background)
    }

    @Test func otherToolsAreNotReadForAnExitStatus() {
        #expect(outcome("log\nexit status 1", tool: "Read") == .succeeded)
        #expect(outcome("old_string not found", tool: "Edit", isError: true) == .callFailed)
    }
}
