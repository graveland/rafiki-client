#if os(macOS)
    import AppKit
    import Carbon.HIToolbox
    import RafikiKit

    /// Reads which key an event is, for the pane keys and for a question answered with letters.
    enum WindowKeyboard {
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
            default:
                return character(event).map(PaneKey.Key.letter)
            }
        }

        /// The key press as a question reads it.
        static func press(_ event: NSEvent) -> EndPrompt.Press {
            EndPrompt.Press(
                character: character(event), isRepeat: event.isARepeat,
                isShortcut: !event.modifierFlags.isDisjoint(with: [.command, .control]),
                hasOption: event.modifierFlags.contains(.option))
        }

        /// The character a key press types. Case is kept: `X` is not `x` in the agent list. A
        /// letter of another alphabet becomes the one the key has on the person's Latin layout,
        /// as it does for the shortcuts of a menu.
        static func character(_ event: NSEvent) -> Character? {
            guard let characters = event.characters, characters.count == 1,
                let character = characters.first
            else { return nil }
            guard character.isLetter, !character.isASCII else { return character }
            return latinCharacter(event) ?? character
        }

        private static func latinCharacter(_ event: NSEvent) -> Character? {
            guard
                let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
                let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
            else { return nil }
            let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
            let shift = event.modifierFlags.contains(.shift) ? UInt32(shiftKey >> 8) : 0
            var deadKeys: UInt32 = 0
            var length = 0
            var units = [UniChar](repeating: 0, count: 4)
            let status = data.withUnsafeBytes { bytes in
                UCKeyTranslate(
                    bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress, event.keyCode,
                    UInt16(kUCKeyActionDown), shift, UInt32(LMGetKbdType()),
                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, units.count, &length, &units)
            }
            guard status == noErr, length == 1 else { return nil }
            return String(utf16CodeUnits: units, count: length).first
        }
    }
#endif
