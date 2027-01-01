import Foundation
import RafikiSDK
import Testing

@testable import RafikiKit

@Suite struct EndPromptTests {
    private func prompt(
        verb: EndPrompt.Verb, live: Int = 0, exited: Int = 0, name: String = "alpha"
    ) -> EndPrompt {
        EndPrompt(
            agentID: "c1", name: name, verb: verb, liveSubagents: live, exitedSubagents: exited)
    }

    @Test func aStopOffersWhatItCanTake() {
        let live = prompt(verb: .stop, live: 2)
        #expect(live.options.map(\.key) == ["a", "o", "k"])
        #expect(live.answer(for: "a") == .themToo)
        #expect(live.answer(for: "o") == .onlyTarget)
        #expect(live.answer(for: "k") == .onlySubagents)
        #expect(live.answer(for: "e") == .cancel)
        #expect(live.answer(for: "y") == .cancel)
        #expect(live.action(for: "a") == EndPrompt.Action(verb: .stop, scope: .targetAndDescendants))
        #expect(live.action(for: "o") == EndPrompt.Action(verb: .stop, scope: .targetOnly))
        #expect(live.action(for: "k") == EndPrompt.Action(verb: .stop, scope: .descendantsOnly))
        #expect(live.action(for: "z") == nil)

        // A stop takes only the live subagents, so with none running there is nothing to take.
        let exited = prompt(verb: .stop, exited: 1)
        #expect(exited.options.map(\.key) == ["o", "e"])
        #expect(exited.answer(for: "a") == .cancel)
        #expect(exited.answer(for: "k") == .cancel)
    }

    @Test func aCloseOffersEveryoneAndItsExitedOnes() {
        let close = prompt(verb: .close, live: 1, exited: 1)
        #expect(close.options.map(\.key) == ["a", "o", "k", "e"])
        #expect(close.answer(for: "e") == .onlyExitedSubagents)
        #expect(
            close.action(for: "e") == EndPrompt.Action(verb: .close, scope: .exitedDescendantsOnly))

        // Closing what has already exited is its own act: a live target survives an `e`.
        let live = prompt(verb: .stop, live: 1, exited: 1)
        #expect(live.answer(for: "e") == .onlyExitedSubagents)
        #expect(live.action(for: "e")?.verb == .close)

        // A close takes subagents even when every one of them has exited.
        let allExited = prompt(verb: .close, exited: 2)
        #expect(allExited.options.map(\.key) == ["a", "o", "k", "e"])
    }

    @Test func anAgentWithNoSubagentsGetsAPlainYes() {
        let plain = prompt(verb: .stop)
        #expect(plain.options.map(\.key) == ["y"])
        #expect(plain.action(for: "y") == EndPrompt.Action(verb: .stop, scope: .targetOnly))
        #expect(plain.action(for: "a") == nil)
        #expect(plain.text == "Stop alpha? x or y = stop, any other key cancels")
        #expect(prompt(verb: .close).text == "Close alpha? x or y = close, any other key cancels")
    }

    @Test func theAskingKeyPressedAgainEndsTheAgentAlone() {
        for verb in [EndPrompt.Verb.stop, .close] {
            for (live, exited) in [(0, 0), (2, 0), (0, 2), (1, 1)] {
                let asked = prompt(verb: verb, live: live, exited: exited)
                #expect(asked.action(for: "x") == EndPrompt.Action(verb: verb, scope: .targetOnly))
                #expect(asked.reply(to: press("x", isRepeat: true)) == .wait)
            }
        }
        #expect(PaneKey.RailVerb(letter: EndPrompt.askingKey) == .endAgent)
    }

    @Test func theSentencePrintsEveryAnswer() {
        let text = prompt(verb: .stop, live: 2, exited: 1).text
        #expect(text.hasPrefix("alpha has 3 subagents (1 exited): "))
        #expect(text.contains("a = stop them too"))
        #expect(text.contains("x or o = stop only alpha"))
        #expect(text.contains("k = stop only its subagents"))
        #expect(text.contains("e = close only its exited ones"))
        #expect(text.hasSuffix("any other key cancels"))
        #expect(prompt(verb: .close, exited: 2).text.hasPrefix("alpha has 2 subagents (all exited): "))
        #expect(prompt(verb: .stop, live: 1).text.hasPrefix("alpha has 1 subagent: "))
    }

    private func press(
        _ character: Character?, isRepeat: Bool = false, isShortcut: Bool = false,
        hasOption: Bool = false
    ) -> EndPrompt.Press {
        EndPrompt.Press(
            character: character, isRepeat: isRepeat, isShortcut: isShortcut, hasOption: hasOption)
    }

    @Test func onlyAFreshBareLetterAnswers() {
        let live = prompt(verb: .stop, live: 2)
        let stopBelow = EndPrompt.Action(verb: .stop, scope: .descendantsOnly)
        #expect(live.reply(to: press("k")) == .run(stopBelow))
        // Command-K held down: its repeats must not read as the printed `k`.
        #expect(live.reply(to: press("k", isRepeat: true, isShortcut: true)) == .wait)
        #expect(live.reply(to: press("k", isRepeat: true)) == .wait)
        #expect(live.reply(to: press("k", isShortcut: true)) == .cancelAndPass)
        #expect(live.reply(to: press("a", isShortcut: true)) == .cancelAndPass)
        #expect(live.reply(to: press("a", hasOption: true)) == .cancel)
        #expect(live.reply(to: press("z")) == .cancel)
        #expect(live.reply(to: press(nil)) == .cancel)
    }

    private func agent(_ id: String, _ name: String, status: String) -> Agent {
        var value = Rafiki_V1_ChildSummary()
        value.childID = id
        value.name = name
        value.status = status
        var tree = AgentTree()
        tree.seed([value])
        return tree.agent(id)!
    }

    @Test func theVerbComesFromTheRow() {
        let exited = agent("gone", "alpha", status: "exited")
        let live = agent("live", "beta", status: "idle")
        #expect(EndPrompt(agent: exited, liveSubagents: 0, exitedSubagents: 0).verb == .close)
        #expect(EndPrompt(agent: live, liveSubagents: 0, exitedSubagents: 0).verb == .stop)
    }

    @Test func theProtectionLabelIsReadAsOne() {
        #expect(CloseProtection.isProtected(["rafiki/close-protection": "1"]))
        #expect(!CloseProtection.isProtected(["rafiki/close-protection": "0"]))
        #expect(!CloseProtection.isProtected([:]))
    }
}
