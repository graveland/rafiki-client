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
    }

    public enum Action: Equatable, Sendable {
        /// Give the keyboard to this pane.
        case focus(Pane)
        /// Move the agent list's selection this many rows, and keep the keyboard there.
        case moveSelection(Int)
    }

    /// What `key` does while `pane` holds the keyboard, or nil when the key is not the window's
    /// and goes to the message box, the focus system or a menu.
    ///
    /// Tab toggles the panes, as the cockpit's Tab does, so a person never lands on a button.
    /// In the agent list, Up and Down move and Return and Escape go to the message box; the
    /// message box keeps its own Up, Down, Return and Escape.
    public static func action(for key: Key, in pane: Pane) -> Action? {
        if key == .tab { return .focus(pane.other) }
        guard pane == .agentList else { return nil }
        switch key {
        case .up: return .moveSelection(-1)
        case .down: return .moveSelection(1)
        case .enter, .escape: return .focus(.messageBox)
        case .tab: return .focus(.messageBox)
        }
    }
}
