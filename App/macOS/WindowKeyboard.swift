#if os(macOS)
    import AppKit
    import Carbon.HIToolbox
    import RafikiKit

    /// Reads the main window's keyboard state for the pane keys: which pane holds the keyboard,
    /// and which key an event is.
    enum WindowKeyboard {
        /// Whether a text field holds the keyboard, which in the main window is the open agent's
        /// message box. The agent list, a button and the bare window hold it otherwise.
        static var isInTextField: Bool {
            (NSApp.keyWindow?.firstResponder as? NSTextView) != nil
        }

        /// The pane key `event` is, or nil when it is not one the window answers itself. Command,
        /// Control and Option belong to menus and the text, so those go past; Shift is allowed on
        /// Tab, which then toggles the panes the same way.
        static func key(_ event: NSEvent) -> PaneKey.Key? {
            guard event.type == .keyDown else { return nil }
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
                return nil
            }
            switch event.keyCode {
            case UInt16(kVK_Tab):
                return .tab
            case UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter):
                return event.modifierFlags.contains(.shift) ? nil : .enter
            case UInt16(kVK_Escape):
                return .escape
            case UInt16(kVK_UpArrow):
                return .up
            case UInt16(kVK_DownArrow):
                return .down
            default:
                return nil
            }
        }
    }
#endif
