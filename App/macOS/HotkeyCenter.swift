#if os(macOS)
    import AppKit
    import Carbon.HIToolbox
    import Observation
    import os

    /// The global shortcuts.
    ///
    /// They are Carbon hotkeys, so the system grants them with no accessibility permission.
    /// The combinations live in UserDefaults. Recording takes the next modified key press and
    /// Escape cancels it. A combination the system refuses stays stored and reports a readable
    /// reason while it is inactive.
    @MainActor @Observable
    final class HotkeyCenter {
        static let shared = HotkeyCenter()

        nonisolated private static let log = Logger(
            subsystem: "dev.graveland.rafiki", category: "hotkey")
        nonisolated private static let signature: OSType = 0x5241_4B49

        /// What a shortcut does. The raw value is the Carbon hotkey id.
        enum Action: UInt32, CaseIterable, Sendable {
            case quickPrompt = 1
            case toggleApp = 2

            fileprivate var defaultsKey: String {
                switch self {
                case .quickPrompt: "quickPromptHotkey"
                case .toggleApp: "toggleAppHotkey"
                }
            }

            /// The shortcut a fresh install starts on.
            fileprivate var initialCombo: Combo {
                switch self {
                case .quickPrompt:
                    Combo(
                        keyCode: UInt16(kVK_Space),
                        modifiers: NSEvent.ModifierFlags([.control, .option]).rawValue)
                case .toggleApp:
                    Combo(
                        keyCode: UInt16(kVK_ANSI_R),
                        modifiers: NSEvent.ModifierFlags([.command, .shift]).rawValue)
                }
            }
        }

        struct Combo: Codable, Equatable, Sendable {
            var keyCode: UInt16
            var modifiers: UInt

            var modifierFlags: NSEvent.ModifierFlags {
                NSEvent.ModifierFlags(rawValue: modifiers)
                    .intersection(.deviceIndependentFlagsMask)
                    .intersection([.control, .option, .shift, .command])
            }

            var displayString: String {
                var parts: [String] = []
                let flags = modifierFlags
                if flags.contains(.control) { parts.append("\u{2303}") }
                if flags.contains(.option) { parts.append("\u{2325}") }
                if flags.contains(.shift) { parts.append("\u{21E7}") }
                if flags.contains(.command) { parts.append("\u{2318}") }
                if let character = Combo.keyCharacter(keyCode) {
                    parts.append(character)
                }
                return parts.joined()
            }

            private static func keyCharacter(_ code: UInt16) -> String? {
                switch Int(code) {
                case kVK_ANSI_A: return "A"
                case kVK_ANSI_S: return "S"
                case kVK_ANSI_D: return "D"
                case kVK_ANSI_F: return "F"
                case kVK_ANSI_G: return "G"
                case kVK_ANSI_H: return "H"
                case kVK_ANSI_J: return "J"
                case kVK_ANSI_K: return "K"
                case kVK_ANSI_L: return "L"
                case kVK_ANSI_Q: return "Q"
                case kVK_ANSI_W: return "W"
                case kVK_ANSI_E: return "E"
                case kVK_ANSI_R: return "R"
                case kVK_ANSI_T: return "T"
                case kVK_ANSI_Y: return "Y"
                case kVK_ANSI_U: return "U"
                case kVK_ANSI_I: return "I"
                case kVK_ANSI_O: return "O"
                case kVK_ANSI_P: return "P"
                case kVK_ANSI_Z: return "Z"
                case kVK_ANSI_X: return "X"
                case kVK_ANSI_C: return "C"
                case kVK_ANSI_V: return "V"
                case kVK_ANSI_B: return "B"
                case kVK_ANSI_N: return "N"
                case kVK_ANSI_M: return "M"
                case kVK_ANSI_0: return "0"
                case kVK_ANSI_1: return "1"
                case kVK_ANSI_2: return "2"
                case kVK_ANSI_3: return "3"
                case kVK_ANSI_4: return "4"
                case kVK_ANSI_5: return "5"
                case kVK_ANSI_6: return "6"
                case kVK_ANSI_7: return "7"
                case kVK_ANSI_8: return "8"
                case kVK_ANSI_9: return "9"
                case kVK_Space: return "Space"
                case kVK_Return: return "\u{21A9}"
                case kVK_Tab: return "\u{21E5}"
                case kVK_Escape: return "\u{238B}"
                default: return "?"
                }
            }
        }

        /// The shortcut of each action. A cleared one is absent.
        private(set) var combos: [Action: Combo] = [:]

        /// The action whose next modified key press becomes its shortcut.
        private(set) var recording: Action?

        /// Why the system refused a shortcut, for each one it refused.
        private(set) var registrationErrors: [Action: String] = [:]

        /// Runs on the main thread when a shortcut is pressed.
        @ObservationIgnored var onPress: ((Action) -> Void)?

        @ObservationIgnored private let userDefaults: UserDefaults
        @ObservationIgnored private var eventHandler: EventHandlerRef?
        @ObservationIgnored private var hotKeyRefs: [Action: EventHotKeyRef] = [:]
        @ObservationIgnored private var recordingMonitor: Any?

        private struct Stored: Codable {
            var combo: Combo?
        }

        private static let eventHandlerUnavailableMessage =
            "Global shortcuts are unavailable (the system event handler could not be installed)"

        init(userDefaults: UserDefaults = .standard) {
            self.userDefaults = userDefaults
            for action in Action.allCases {
                if let data = userDefaults.data(forKey: action.defaultsKey),
                    let stored = try? JSONDecoder().decode(Stored.self, from: data)
                {
                    combos[action] = stored.combo
                } else {
                    combos[action] = action.initialCombo
                }
            }
            registerAll()
        }

        isolated deinit {
            if let monitor = recordingMonitor { NSEvent.removeMonitor(monitor) }
            for ref in hotKeyRefs.values { UnregisterEventHotKey(ref) }
            if let handler = eventHandler { RemoveEventHandler(handler) }
        }

        // MARK: - Recording

        /// Takes the next modified key press as the action's shortcut. Escape cancels. No
        /// shortcut works meanwhile, so a combination in use can be pressed too.
        func startRecording(_ action: Action) {
            cancelRecording()
            recording = action
            Action.allCases.forEach(unregister)
            recordingMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) {
                [weak self] event in
                let keyCode = event.keyCode
                let modifiers = event.modifierFlags
                    .intersection(.deviceIndependentFlagsMask)
                    .intersection([.control, .option, .shift, .command]).rawValue
                let consumed = MainActor.assumeIsolated {
                    self?.handleRecordingKey(keyCode: keyCode, modifiers: modifiers) ?? false
                }
                return consumed ? nil : event
            }
        }

        func cancelRecording() {
            guard recording != nil else { return }
            endRecording()
            registerAll()
        }

        private func endRecording() {
            recording = nil
            if let monitor = recordingMonitor {
                NSEvent.removeMonitor(monitor)
                recordingMonitor = nil
            }
        }

        /// Removes the action's shortcut until a new one is recorded.
        func clear(_ action: Action) {
            endRecording()
            set(nil, for: action)
        }

        private func set(_ combo: Combo?, for action: Action) {
            combos[action] = combo
            persist(action)
            registerAll()
        }

        /// Takes one recorded key press. Returns false to pass the event on.
        private func handleRecordingKey(keyCode: UInt16, modifiers: UInt) -> Bool {
            guard let action = recording else { return false }
            if keyCode == UInt16(kVK_Escape) {
                cancelRecording()
                return true
            }
            let flags = NSEvent.ModifierFlags(rawValue: modifiers)
            guard !flags.intersection([.control, .option, .command]).isEmpty else { return false }
            let combo = Combo(keyCode: keyCode, modifiers: modifiers)
            endRecording()
            set(combo, for: action)
            return true
        }

        // MARK: - Registration

        private func persist(_ action: Action) {
            do {
                let data = try JSONEncoder().encode(Stored(combo: combos[action]))
                userDefaults.set(data, forKey: action.defaultsKey)
            } catch {
                Self.log.error("could not encode a shortcut")
            }
        }

        private func registerAll() {
            Action.allCases.forEach(unregister)
            Action.allCases.forEach(register)
        }

        private func register(_ action: Action) {
            registrationErrors[action] = nil
            guard let combo = combos[action] else { return }
            guard installEventHandler() else {
                registrationErrors[action] = Self.eventHandlerUnavailableMessage
                return
            }
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(combo.keyCode),
                Self.carbonModifiers(from: combo.modifierFlags),
                EventHotKeyID(signature: Self.signature, id: action.rawValue),
                GetApplicationEventTarget(),
                0,
                &ref)
            if status == noErr, let ref {
                hotKeyRefs[action] = ref
                Self.log.info("registered the shortcut \(combo.displayString, privacy: .public)")
            } else {
                let message = Self.registrationErrorMessage(status: status, combo: combo)
                registrationErrors[action] = message
                Self.log.error("RegisterEventHotKey failed: \(message, privacy: .public)")
            }
        }

        private func unregister(_ action: Action) {
            guard let ref = hotKeyRefs.removeValue(forKey: action) else { return }
            let status = UnregisterEventHotKey(ref)
            if status != noErr {
                Self.log.error("UnregisterEventHotKey failed: OSStatus \(status, privacy: .public)")
            }
        }

        private func installEventHandler() -> Bool {
            guard eventHandler == nil else { return true }
            var eventType = EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed))
            let pointer = Unmanaged.passUnretained(self).toOpaque()
            var handlerRef: EventHandlerRef?
            let status = InstallEventHandler(
                GetApplicationEventTarget(),
                Self.hotkeyCallback,
                1,
                &eventType,
                pointer,
                &handlerRef)
            if status == noErr, let handlerRef {
                eventHandler = handlerRef
                return true
            }
            Self.log.error("InstallEventHandler failed: OSStatus \(status, privacy: .public)")
            return false
        }

        private static func registrationErrorMessage(status: OSStatus, combo: Combo) -> String {
            if status == OSStatus(eventHotKeyExistsErr) {
                return "\(combo.displayString) is already in use by another shortcut"
            }
            return "Couldn't register \(combo.displayString) (error \(status))"
        }

        private static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
            var modifiers: UInt32 = 0
            if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
            if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
            if flags.contains(.option) { modifiers |= UInt32(optionKey) }
            if flags.contains(.control) { modifiers |= UInt32(controlKey) }
            return modifiers
        }

        // MARK: - Carbon event handler

        nonisolated private static let hotkeyCallback: EventHandlerUPP = {
            (_, event, userData) -> OSStatus in
            guard let userData, let event else { return OSStatus(eventNotHandledErr) }
            let center = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()

            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID)
            guard status == noErr else {
                HotkeyCenter.log.error(
                    "GetEventParameter failed in hotkey callback: OSStatus \(status, privacy: .public)")
                return status
            }
            guard hotKeyID.signature == HotkeyCenter.signature,
                let action = Action(rawValue: hotKeyID.id)
            else {
                return OSStatus(eventNotHandledErr)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { center.onPress?(action) }
            }
            return noErr
        }
    }
#endif
