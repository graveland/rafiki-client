#if os(macOS)
    import AppKit
    import Carbon.HIToolbox
    import SwiftUI

    /// A non-activating floating panel that hosts a SwiftUI view.
    ///
    /// The panel sits on the active Space above full-screen apps, remembers its
    /// frame, and hides on Escape or its close button. One panel is reused for
    /// every show, with fresh content. `makeKey` decides whether it takes the
    /// keyboard: the quick prompt passes true so typing lands in it, the question
    /// popup passes false so the keyboard stays where the operator is typing.
    /// `isInWindowCycle` lets the keyboard reach it with the shortcut for the next window.
    @MainActor
    final class FloatingPanel: NSObject, NSWindowDelegate {
        /// The panel window, or nil before the first show.
        private(set) var window: NSPanel?

        /// Called when the panel hides through Escape or its close button.
        var onClose: (() -> Void)?

        /// Asked on Escape or its close button before hiding. When set, the
        /// panel waits for the owner to hide it; when nil it hides directly.
        var onRequestClose: (() -> Void)?

        var isVisible: Bool { window?.isVisible ?? false }

        private let title: String
        private let frameAutosaveName: String
        private let defaultContentSize: NSSize
        private let minContentSize: NSSize?
        private let isInWindowCycle: Bool

        init(
            title: String,
            frameAutosaveName: String,
            defaultContentSize: NSSize,
            minContentSize: NSSize? = nil,
            isInWindowCycle: Bool = false
        ) {
            self.title = title
            self.frameAutosaveName = frameAutosaveName
            self.defaultContentSize = defaultContentSize
            self.minContentSize = minContentSize
            self.isInWindowCycle = isInWindowCycle
            super.init()
        }

        /// Shows `content` in the panel. A panel already open keeps the frame the
        /// operator gave it.
        func show<Content: View>(_ content: Content, makeKey: Bool) {
            let controller = NSHostingController(rootView: content)
            controller.sizingOptions = [.minSize]
            if let window {
                let frame = window.frame
                window.contentViewController = controller
                window.setFrame(frame, display: false)
                present(window, makeKey: makeKey)
                return
            }

            let panel = FloatingPanelWindow(
                contentRect: NSRect(origin: .zero, size: defaultContentSize),
                styleMask: [.nonactivatingPanel, .titled, .closable, .resizable],
                backing: .buffered,
                defer: false)
            panel.title = title
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            // AppKit leaves a floating panel out of "Move focus to next window".
            panel.collectionBehavior.insert(isInWindowCycle ? .participatesInCycle : .ignoresCycle)
            panel.hidesOnDeactivate = false
            // A question or the quick prompt must still open while the app is hidden.
            panel.canHide = false
            panel.isReleasedWhenClosed = false
            panel.isMovableByWindowBackground = true
            panel.delegate = self
            panel.onEscape = { [weak self] in self?.requestClose() }
            if let minContentSize {
                panel.contentMinSize = minContentSize
            }
            panel.contentViewController = controller
            panel.setFrameAutosaveName(frameAutosaveName)
            if !panel.setFrameUsingName(frameAutosaveName) {
                panel.setContentSize(defaultContentSize)
                panel.center()
            }
            window = panel
            present(panel, makeKey: makeKey)
        }

        /// Hides the panel and releases its content. The window is reused on the
        /// next show and keeps its position and size.
        func hide() {
            guard let window else { return }
            let frame = window.frame
            window.orderOut(nil)
            window.contentViewController = nil
            window.setFrame(frame, display: false)
            onClose?()
        }

        private func present(_ panel: NSPanel, makeKey: Bool) {
            if makeKey {
                panel.makeKeyAndOrderFront(nil)
            } else {
                panel.orderFrontRegardless()
            }
        }

        private func requestClose() {
            if let onRequestClose {
                onRequestClose()
            } else {
                hide()
            }
        }

        // MARK: - NSWindowDelegate

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            requestClose()
            return false
        }
    }

    /// The panel's window: it may become key on a click, and Escape hides it.
    private final class FloatingPanelWindow: NSPanel {
        var onEscape: (() -> Void)?

        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }

        override func cancelOperation(_ sender: Any?) {
            onEscape?()
        }

        override func keyDown(with event: NSEvent) {
            let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
            if event.keyCode == UInt16(kVK_Escape), flags.isEmpty {
                onEscape?()
                return
            }
            super.keyDown(with: event)
        }
    }
#endif
