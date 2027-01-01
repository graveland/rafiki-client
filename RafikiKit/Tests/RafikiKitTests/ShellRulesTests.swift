import Foundation
import RafikiSDK
import Testing

@testable import RafikiKit

@Suite struct ShellRulesTests {
    private func agent(
        id: String = "c_a", title: String = "alpha", model: String = "m",
        display: Agent.Display = .idle, waitingOn: String = "", message: String = "",
        costUSD: Double? = nil
    ) -> Agent {
        Agent(
            id: id, name: title, model: model, kind: "fundi", cwd: "/w", parentID: nil,
            isNative: false, status: "running", display: display, waitingOn: waitingOn,
            message: message, costUSD: costUSD)
    }

    @Test func aVersionMismatchNamesTheOlderSide() {
        let appIsOlder =
            "This app is older than the server. Update the app, which is built for rafiki 0.9.21."
        let serverIsOlder =
            "The server is older than this app. Update rafiki on the server to 0.9.21."
        for (mismatch, summary) in [
            (VersionMismatch.epoch(app: 8, daemon: 12), appIsOlder), (.appTooOld, appIsOlder),
            (.epoch(app: 8, daemon: 7), serverIsOlder), (.epoch(app: 8, daemon: nil), serverIsOlder),
            (.serverTooOld(level: 7), serverIsOlder),
        ] {
            #expect(mismatch.summary(version: "0.9.21") == summary)
        }
        #expect(VersionMismatch.epoch(app: 8, daemon: 7).details == ["App epoch 8", "Server epoch 7"])
        #expect(VersionMismatch.epoch(app: 8, daemon: nil).details.last == "Server epoch: none")
        #expect(VersionMismatch.serverTooOld(level: 7).details.last == "Server API level 7")
    }

    @Test func onlyVersionErrorsAreAVersionMismatch() {
        #expect(
            VersionMismatch(RafikiError(.apiLevelTooOld(daemon: 7), message: "old"))
                == .serverTooOld(level: 7))
        #expect(
            VersionMismatch(
                RafikiError(
                    .other(.failedPrecondition), message: "upgrade", reason: "protocol_mismatch"))
                == .appTooOld)
        #expect(
            VersionMismatch(
                RafikiError(.other(.failedPrecondition), message: "no", reason: "not_exited")) == nil)
        #expect(VersionMismatch(RafikiError(.unavailable, message: "down")) == nil)
    }

    @Test func serverCheckOutcomesAreDistinct() {
        let wrong = ServerCheck.outcome(for: RafikiError(.unauthenticated, message: "no"))
        let unreachable = ServerCheck.outcome(for: RafikiError(.unavailable, message: "down"))
        let deadline = ServerCheck.outcome(
            for: RafikiError(.other(.deadlineExceeded), message: "slow"))
        let epoch = ServerCheck.outcome(
            for: RafikiError(.epochMismatch(daemon: 7), message: "mismatch"))
        let failed = ServerCheck.outcome(for: RafikiError(.other(.permissionDenied), message: "no"))
        #expect(wrong == .wrongToken)
        #expect(unreachable == .unreachable)
        #expect(deadline == .unreachable)
        #expect(epoch == .versionMismatch(.epoch(app: RafikiProtocol.epoch, daemon: 7)))
        #expect(failed == .failed("no"))
        let messages: Set<String> = [
            wrong.message ?? "", unreachable.message ?? "", epoch.message ?? "",
        ]
        #expect(messages.count == 3)
        #expect(unreachable.canSaveAnyway)
        #expect(!wrong.canSaveAnyway)
        #expect(!epoch.canSaveAnyway)
        #expect(ServerCheckOutcome.ok.message == nil)
    }

    @Test func aCheckMakesOneListChildren() async throws {
        let server = try await StubServer { _ in try .unary(Rafiki_V1_ListChildrenResponse()) }
        #expect(await ServerCheck.run(address: server.url, token: "t") == .ok)
        #expect(server.requests.count == 1)
        #expect(server.requests.first?.method == "ListChildren")
    }

    @Test func aCheckDistinguishesTheFailures() async throws {
        let refused = try await StubServer { _ in try .error(401, code: "unauthenticated") }
        #expect(await ServerCheck.run(address: refused.url, token: "t") == .wrongToken)
        let down = try await StubServer { _ in StubServer.Answer.proxyError(503) }
        #expect(await ServerCheck.run(address: down.url, token: "t") == .unreachable)
        let mismatch = try await StubServer { _ in
            var answer = try StubServer.Answer.unary(Rafiki_V1_ListChildrenResponse())
            answer.headers["Rafiki-Protocol"] = "7"
            return answer
        }
        #expect(
            await ServerCheck.run(address: mismatch.url, token: "t")
                == .versionMismatch(.epoch(app: RafikiProtocol.epoch, daemon: 7)))
        #expect(await ServerCheck.run(address: refused.url, token: "bad token") == .invalidToken)
    }

    @Test func endpointMovesFollowSchemeHostAndPort() {
        func url(_ text: String) -> URL { URL(string: text)! }
        #expect(!ServerEndpoint.moved(from: url("https://a.test"), to: url("https://a.test/v1")))
        #expect(!ServerEndpoint.moved(from: url("https://a.test"), to: url("https://a.test:443")))
        #expect(ServerEndpoint.moved(from: url("https://a.test"), to: url("http://a.test")))
        #expect(ServerEndpoint.moved(from: url("https://a.test"), to: url("https://b.test")))
        #expect(ServerEndpoint.moved(from: url("https://a.test"), to: url("https://a.test:8443")))
    }

    @Test func aStoredTokenIsNeverCheckedAgainstAMovedEndpoint() {
        #expect(
            ServerCheck.tokenToCheck(typed: "new", stored: "old", endpointMoved: true) == "new")
        #expect(ServerCheck.tokenToCheck(typed: " ", stored: "old", endpointMoved: true) == nil)
        #expect(ServerCheck.tokenToCheck(typed: "", stored: "old", endpointMoved: true) == nil)
        #expect(
            ServerCheck.tokenToCheck(typed: "", stored: "old", endpointMoved: false) == "old")
        #expect(
            ServerCheck.tokenToCheck(typed: " new ", stored: "old", endpointMoved: false) == "new")
        #expect(ServerCheck.tokenToCheck(typed: "", stored: nil, endpointMoved: false) == nil)
    }

    @Test func agentRowsCarryStateDetailAndCost() {
        let working = agent(display: .working, waitingOn: "model")
        let waiting = agent(display: .waiting, waitingOn: "model")
        let wantsYou = agent(display: .waiting, waitingOn: "question")
        let failed = agent(display: .failed, message: "bad key")
        let idle = agent(display: .idle)
        let exited = agent(display: .exited)
        let symbols = [working, waiting, wantsYou, failed, idle, exited].map(AgentRowText.symbol)
        #expect(Set(symbols).count == symbols.count)
        #expect(AgentRowText.accessibilityLabel(for: working) == "Working")
        #expect(AgentRowText.accessibilityLabel(for: wantsYou) == "Waiting on you")
        #expect(AgentRowText.accessibilityLabel(for: waiting) == "Waiting on model")
        #expect(AgentRowText.accessibilityLabel(for: failed) == "Failed")
        #expect(AgentRowText.accessibilityLabel(for: idle) == "Idle")
        #expect(AgentRowText.accessibilityLabel(for: exited) == "Exited")
        #expect(AgentRowText.detail(for: waiting) == "Waiting on model")
        #expect(AgentRowText.detail(for: wantsYou) == "Waiting on you")
        #expect(AgentRowText.detail(for: failed) == "bad key")
        #expect(AgentRowText.detail(for: idle).isEmpty)
        #expect(AgentRowText.costText(nil) == nil)
        #expect(AgentRowText.costText(0) == "$0.00")
        #expect(AgentRowText.costText(1.5) == "$1.50")
        #expect(AgentRowText.isWorking(working))
        #expect(!AgentRowText.isWorking(waiting))
        #expect(AgentRowText.isExited(exited))
    }

    @Test func stopAndCloseNameTheAgentAndItsSubagents() {
        let parent = agent(title: "alpha")
        #expect(AgentActionText.subagentPhrase(1) == "1 subagent")
        #expect(AgentActionText.subagentPhrase(3) == "3 subagents")
        #expect(AgentActionText.stopTitle(parent) == "Stop alpha?")
        #expect(AgentActionText.stopOnly(parent) == "Stop alpha")
        #expect(
            AgentActionText.stopWithSubagents(parent, subagentCount: 2)
                == "Stop alpha and its 2 subagents")
        #expect(AgentActionText.closeWithSubagents(parent, subagentCount: 1).contains("and its 1 subagent"))
        #expect(AgentActionText.stopMessage(parent, subagentCount: 0) == "This stops alpha.")
    }

    @Test func theFleetCloseNamesItsCount() {
        #expect(AgentActionText.exitedPhrase(1) == "1 exited agent")
        #expect(AgentActionText.exitedPhrase(4) == "4 exited agents")
        #expect(AgentActionText.closeExitedTitle(1) == "Close 1 exited agent?")
        #expect(AgentActionText.closeExitedTitle(3) == "Close 3 exited agents?")
        #expect(AgentActionText.closeExitedButton(2) == "Close 2 exited agents")
        #expect(AgentActionText.closeExitedMessage.contains("transcript is kept"))
    }

    @Test func cachedAgeReadsAsAPhrase() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func at(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
        #expect(CachedAge.text(since: at(5), now: now) == "just now")
        #expect(CachedAge.text(since: at(60), now: now) == "1 minute ago")
        #expect(CachedAge.text(since: at(600), now: now) == "10 minutes ago")
        #expect(CachedAge.text(since: at(7200), now: now) == "2 hours ago")
        #expect(CachedAge.text(since: at(172_800), now: now) == "2 days ago")
        #expect(
            CachedAge.line(cachedAt: at(600), now: now)
                == "Offline. Showing cached data from 10 minutes ago.")
    }

    @Test func serverDisplayNameAndText() {
        let named = ServerProfile(name: "Home", url: URL(string: "https://home.test")!)
        let blank = ServerProfile(name: "  ", url: URL(string: "https://home.test")!)
        #expect(named.displayName == "Home")
        #expect(blank.displayName == "https://home.test")
        #expect(ServerActionText.signOutTitle(named) == "Sign out of Home?")
        #expect(ServerActionText.removeMessage(blank).contains("https://home.test"))
        #expect(ServerActionText.moveTitle(named).contains("Home"))
        let moveMessage = ServerActionText.moveMessage(named)
        for part in ["Home", "token", "cache", "drafts", "spawn form"] {
            #expect(moveMessage.contains(part))
        }
    }

    @Test func aStoreOtherProblemShowsItsMessage() {
        let error = RafikiError(.other(.internalError), message: "disk full")
        #expect(SessionProblemText.message(.other(error)) == "disk full")
        let blank = RafikiError(.other(.internalError), message: "  ")
        #expect(SessionProblemText.message(.other(blank)) == "The server reported an error.")
        #expect(SessionProblemText.message(.signInNeeded) == nil)
        #expect(SessionProblemText.message(.versionMismatch(.appTooOld)) == nil)
        #expect(SessionProblemText.message(nil) == nil)
    }

    @Test func aBrowserResultAppliesOnlyToTheSameEndpoint() {
        func url(_ text: String) -> URL { URL(string: text)! }
        let origin = url("https://a.test")
        #expect(
            ServerBrowserSignIn.applies(
                resultAddress: origin, currentAddress: url("https://a.test/v1")))
        #expect(
            !ServerBrowserSignIn.applies(
                resultAddress: origin, currentAddress: url("https://b.test")))
        #expect(
            !ServerBrowserSignIn.applies(
                resultAddress: origin, currentAddress: url("http://a.test")))
        #expect(ServerBrowserSignIn.applies(resultAddress: nil, currentAddress: origin) == false)
        #expect(ServerBrowserSignIn.applies(resultAddress: origin, currentAddress: nil) == false)
    }

    @Test func aBrowserTokenClearsWhenTheEndpointMoves() {
        func url(_ text: String) -> URL { URL(string: text)! }
        let origin = url("https://a.test")
        #expect(
            !ServerBrowserSignIn.clearsToken(
                previous: origin, next: url("https://a.test/v1"), token: "t",
                browserToken: "t"))
        #expect(
            ServerBrowserSignIn.clearsToken(
                previous: origin, next: url("https://b.test"), token: "t", browserToken: "t"))
        #expect(
            ServerBrowserSignIn.clearsToken(
                previous: origin, next: url("http://a.test"), token: "t", browserToken: "t"))
        #expect(
            ServerBrowserSignIn.clearsToken(
                previous: origin, next: url("https://a.test:8443"), token: "t", browserToken: "t"))
        #expect(
            !ServerBrowserSignIn.clearsToken(
                previous: origin, next: url("https://b.test"), token: "typed",
                browserToken: "t"))
        #expect(
            !ServerBrowserSignIn.clearsToken(
                previous: origin, next: url("https://b.test"), token: "t", browserToken: nil))
        #expect(
            ServerBrowserSignIn.clearsToken(
                previous: origin, next: nil, token: "t", browserToken: "t"))
    }

    @Test func aWaitingAgentSaysWhatFor() {
        func text(_ on: String, busy: [Agent] = [], message: String = "") -> String? {
            AgentRowText.waiting(
                for: agent(display: .waiting, waitingOn: on, message: message), busy: busy)
        }
        #expect(text("job") == "Waiting for a background job")
        #expect(text("schedule") == "Waiting for a scheduled wakeup")
        let two = AgentRowText.waiting(
            for: agent(display: .waiting, waitingOn: "job"), busy: [], jobs: 2)
        #expect(two == "Waiting for 2 background jobs")
        #expect(text("question") == "Waiting for your answer")
        #expect(text("operator")?.hasPrefix("Over budget.") == true)
        #expect(text("events") == "Waiting for queued events")
        #expect(text("children") == "Waiting for a subagent")
        #expect(text("children", busy: [agent(title: "links")]) == "Waiting for links")
        #expect(text("children", busy: [agent(), agent()]) == "Waiting for 2 subagents")
        #expect(text("tide") == "Waiting for tide")
        let limited = "rate limited (HTTP 429); auto-resume at 2026-12-26T20:20:00Z"
        #expect(text("schedule", message: limited) == nil)
        #expect(AgentRowText.waiting(for: agent(display: .working), busy: []) == nil)
        #expect(AgentRowText.waiting(for: agent(), busy: []) == nil)
    }
}
