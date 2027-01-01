/// The keys the main window answers itself, before the focus system or a menu sees them:
/// the switch between the message box and the agent list, and the agent list's own movement.
///
/// The rest of the keyboard belongs to whoever holds it: the message box keeps Return, the
/// arrows and Escape, and the menu keeps Command with a letter, an arrow or a digit.
public enum PaneKey {
    /// Which of the two panes of the main window holds the keyboard.
    public enum Pane: Sendable {
        case messageBox
        case agentList

        /// The other pane.
        public var other: Pane {
            self == .messageBox ? .agentList : .messageBox
        }
    }

    /// A key the window answers itself. Every other key is not the window's.
    public enum Key: Sendable {
        case tab
        case up
        case down
        case enter
        case escape
        /// A character key with no Command, Control or Option held.
        case letter(Character)
    }

    /// A verb the agent list answers with a bare letter, as the cockpit's rail does. Lowercase
    /// is one agent; a capital is the heavier or fleet-wide form. Only letters whose verb the app
    /// has are here: an unknown letter is not the window's key.
    public enum RailVerb: Equatable, Sendable {
        /// `n`: open the new agent form.
        case newAgent
        /// `x`: stop the agent, or close it when it has exited.
        case endAgent
        /// `X`: close every exited agent.
        case closeExited
        /// `r`: resume the exited agent.
        case resume
        /// `e`: edit the agent.
        case edit
        /// `l`: protect the agent from close, or clear that.
        case toggleProtection

        public init?(letter: Character) {
            switch letter {
            case "n": self = .newAgent
            case "x": self = .endAgent
            case "X": self = .closeExited
            case "r": self = .resume
            case "e": self = .edit
            case "l": self = .toggleProtection
            default: return nil
            }
        }
    }

    public enum Action: Equatable, Sendable {
        /// Give the keyboard to this pane.
        case focus(Pane)
        /// Move the agent list's selection this many rows, and keep the keyboard there.
        case moveSelection(Int)
        /// Run a verb of the agent list.
        case railVerb(RailVerb)
    }

    /// What `key` does while `pane` holds the keyboard, or nil when the key is not the window's
    /// and goes to the message box, the focus system or a menu.
    ///
    /// Tab toggles the panes, as the cockpit's Tab does, so a person never lands on a button.
    /// In the agent list, Up and Down move and Return and Escape go to the message box; the
    /// message box keeps its own Up, Down, Return and Escape.
    public static func action(for key: Key, in pane: Pane) -> Action? {
        if case .letter(let character) = key {
            guard pane == .agentList, let verb = RailVerb(letter: character) else { return nil }
            return .railVerb(verb)
        }
        switch key {
        case .tab: return .focus(pane.other)
        case .up: return pane == .agentList ? .moveSelection(-1) : nil
        case .down: return pane == .agentList ? .moveSelection(1) : nil
        case .enter, .escape: return pane == .agentList ? .focus(.messageBox) : nil
        case .letter: return nil
        }
    }
}
