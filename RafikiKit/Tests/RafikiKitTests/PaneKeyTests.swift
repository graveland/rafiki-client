import Testing

@testable import RafikiKit

@Suite struct PaneKeyTests {
    @Test func tabTogglesThePanes() {
        #expect(PaneKey.action(for: .tab, in: .messageBox) == .focus(.agentList))
        #expect(PaneKey.action(for: .tab, in: .agentList) == .focus(.messageBox))
        #expect(PaneKey.Pane.messageBox.other == .agentList)
        #expect(PaneKey.Pane.agentList.other == .messageBox)
    }

    @Test func theMessageBoxKeepsItsOwnKeys() {
        for key in [PaneKey.Key.up, .down, .enter, .escape] {
            #expect(PaneKey.action(for: key, in: .messageBox) == nil, "\(key) belongs to the message box")
        }
    }

    @Test func bareLettersAreTheAgentListVerbs() {
        #expect(PaneKey.action(for: .letter("n"), in: .agentList) == .railVerb(.newAgent))
        #expect(PaneKey.action(for: .letter("x"), in: .agentList) == .railVerb(.endAgent))
        #expect(PaneKey.action(for: .letter("X"), in: .agentList) == .railVerb(.closeExited))
        #expect(PaneKey.action(for: .letter("r"), in: .agentList) == .railVerb(.resume))
        #expect(PaneKey.action(for: .letter("e"), in: .agentList) == .railVerb(.edit))
        #expect(PaneKey.action(for: .letter("l"), in: .agentList) == .railVerb(.toggleProtection))
        // A letter whose verb the app does not have is not the window's key.
        #expect(PaneKey.action(for: .letter("q"), in: .agentList) == nil)
        #expect(PaneKey.action(for: .letter("t"), in: .agentList) == nil)
    }

    @Test func theMessageBoxKeepsLetters() {
        for letter in ["n", "x", "X", "r", "e", "l"] as [Character] {
            #expect(PaneKey.action(for: .letter(letter), in: .messageBox) == nil, "\(letter)")
        }
    }

    @Test func theAgentListMovesAndHandsBackTheKeyboard() {
        #expect(PaneKey.action(for: .up, in: .agentList) == .moveSelection(-1))
        #expect(PaneKey.action(for: .down, in: .agentList) == .moveSelection(1))
        #expect(PaneKey.action(for: .enter, in: .agentList) == .focus(.messageBox))
        #expect(PaneKey.action(for: .escape, in: .agentList) == .focus(.messageBox))
    }
}
