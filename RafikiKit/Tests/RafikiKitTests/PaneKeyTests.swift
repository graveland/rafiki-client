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

    @Test func theAgentListMovesAndHandsBackTheKeyboard() {
        #expect(PaneKey.action(for: .up, in: .agentList) == .moveSelection(-1))
        #expect(PaneKey.action(for: .down, in: .agentList) == .moveSelection(1))
        #expect(PaneKey.action(for: .enter, in: .agentList) == .focus(.messageBox))
        #expect(PaneKey.action(for: .escape, in: .agentList) == .focus(.messageBox))
    }
}
