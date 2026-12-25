#if os(macOS)
    import AppKit
    import Carbon.HIToolbox
    import Observation
    import os

    /// The global shortcut for the quick prompt.
    ///
    /// One Carbon hotkey, so the system grants it with no accessibility permission.
    /// The combination lives in UserDefaults. Recording takes the next modified key
    /// press and Escape cancels it. A combination the system refuses stays stored
    /// and reports a readable reason while it is inactive.
    @MainActor @Observable
    final class HotkeyCenter {
        static let shared = HotkeyCenter()

        nonisolated private static let log = Logger(
            subsystem: "dev.graveland.Rafiki", category: "hotkey")
        private static let defaultsKey = "quickPromptHotkey"
        nonisolated private static let signature: OSType = 0x5241_4B49
        nonisolated private static let hotkeyID: UInt32 = 1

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

        /// Control-Option-Space, the shortcut a fresh install starts on.
        static let defaultQuickPrompt = Combo(
            keyCode: UInt16(kVK_Space),
            modifiers: NSEvent.ModifierFlags([.control, .option]).rawValue)

        /// The quick prompt shortcut, or nil when cleared. Setting persists it and
        /// registers it with the system.
        var quickPrompt: Combo? {
            didSet {
                guard quickPrompt != oldValue else { return }
                persist()
                register()
            }
        }

        /// Whether the next modified key press becomes the shortcut.
        private(set) var isRecording = false

        /// Why the system refused the current combination, or nil when it is
        /// registered or cleared.
        private(set) var registrationError: String?

        /// Whether the current combination holds a live registration.
        var isRegistered: Bool { hotKeyRef != nil }

        /// Runs on the main thread when the shortcut is pressed.
        @ObservationIgnored var onQuickPrompt: (() -> Void)?

        @ObservationIgnored private let userDefaults: UserDefaults
        @ObservationIgnored private var eventHandler: EventHandlerRef?
        @ObservationIgnored private var hotKeyRef: EventHotKeyRef?
        @ObservationIgnored private var recordingMonitor: Any?

        private struct Stored: Codable {
            var combo: Combo?
        }

        private static let eventHandlerUnavailableMessage =
            "Global shortcuts are unavailable (the system event handler could not be installed)"

        init(userDefaults: UserDefaults = .standard) {
            self.userDefaults = userDefaults
            if let data = userDefaults.data(forKey: Self.defaultsKey),
                let stored = try? JSONDecoder().decode(Stored.self, from: data)
            {
                self.quickPrompt = stored.combo
            } else {
                self.quickPrompt = Self.defaultQuickPrompt
            }
            register()
        }

        isolated deinit {
            if let monitor = recordingMonitor { NSEvent.removeMonitor(monitor) }
            if let ref = hotKeyRef { UnregisterEventHotKey(ref) }
            if let handler = eventHandler { RemoveEventHandler(handler) }
        }

        // MARK: - Recording

        /// Takes the next modified key press as the shortcut. Escape cancels.
        func startRecording() {
            guard !isRecording else { return }
            isRecording = true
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
            isRecording = false
            if let monitor = recordingMonitor {
                NSEvent.removeMonitor(monitor)
                recordingMonitor = nil
            }
        }

        /// Removes the shortcut and unregisters it, so the prompt no longer opens
        /// from the keyboard until a new combination is recorded.
        func clear() {
            cancelRecording()
            quickPrompt = nil
        }

        /// Takes one recorded key press. Returns false to pass the event on.
        private func handleRecordingKey(keyCode: UInt16, modifiers: UInt) -> Bool {
            guard isRecording else { return false }
            if keyCode == UInt16(kVK_Escape) {
                cancelRecording()
                return true
            }
            let flags = NSEvent.ModifierFlags(rawValue: modifiers)
            guard !flags.intersection([.control, .option, .command]).isEmpty else { return false }
            let combo = Combo(keyCode: keyCode, modifiers: modifiers)
            cancelRecording()
            quickPrompt = combo
            return true
        }

        // MARK: - Registration

        private func persist() {
            do {
                let data = try JSONEncoder().encode(Stored(combo: quickPrompt))
                userDefaults.set(data, forKey: Self.defaultsKey)
            } catch {
                Self.log.error("could not encode the quick prompt shortcut")
            }
        }

        private func register() {
            unregister()
            guard let combo = quickPrompt else {
                registrationError = nil
                return
            }
            guard installEventHandler() else {
                registrationError = Self.eventHandlerUnavailableMessage
                return
            }
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(combo.keyCode),
                Self.carbonModifiers(from: combo.modifierFlags),
                EventHotKeyID(signature: Self.signature, id: Self.hotkeyID),
                GetApplicationEventTarget(),
                0,
                &ref)
            if status == noErr, let ref {
                hotKeyRef = ref
                registrationError = nil
                Self.log.info(
                    "registered the quick prompt shortcut \(combo.displayString, privacy: .public)")
            } else {
                hotKeyRef = nil
                let message = Self.registrationErrorMessage(status: status, combo: combo)
                registrationError = message
                Self.log.error("RegisterEventHotKey failed: \(message, privacy: .public)")
            }
        }

        private func unregister() {
            guard let ref = hotKeyRef else { return }
            let status = UnregisterEventHotKey(ref)
            if status != noErr {
                Self.log.error("UnregisterEventHotKey failed: OSStatus \(status, privacy: .public)")
            }
            hotKeyRef = nil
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
            guard hotKeyID.signature == HotkeyCenter.signature, hotKeyID.id == HotkeyCenter.hotkeyID else {
                return OSStatus(eventNotHandledErr)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { center.fire() }
            }
            return noErr
        }

        fileprivate func fire() {
            onQuickPrompt?()
        }
    }
#endif
