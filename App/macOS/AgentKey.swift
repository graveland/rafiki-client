#if os(macOS)
    import SwiftUI

    /// The keys the Mac's menus show for the agent verbs. One table, so the Agent
    /// menu and the row's context menu cannot name different keys for the same
    /// verb. `docs/keyboard.md` lists the same keys for the person.
    enum AgentKey {
        case pin
        case edit
        case stop
        case close
        case closeExited
        case protect

        var key: KeyEquivalent {
            switch self {
            case .pin, .protect: return "p"
            case .edit: return "e"
            case .stop: return "k"
            case .close, .closeExited: return .delete
            }
        }

        var modifiers: EventModifiers {
            switch self {
            case .close: return [.command, .shift]
            case .closeExited: return [.command, .shift, .option]
            case .protect: return [.command, .shift]
            case .pin, .edit, .stop: return .command
            }
        }
    }

    extension View {
        /// Names `key` beside a menu item and binds it where the item lives in a menu.
        /// Nil leaves the item bare, for a row the key would not act on: a context
        /// menu acts on the agent that was clicked, the key on the selected one.
        @ViewBuilder func agentShortcut(_ key: AgentKey?) -> some View {
            if let key {
                keyboardShortcut(key.key, modifiers: key.modifiers)
            } else {
                self
            }
        }
    }
#endif
