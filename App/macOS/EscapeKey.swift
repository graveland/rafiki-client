#if os(macOS)
    import AppKit
    import Carbon.HIToolbox
    import SwiftUI

    extension View {
        /// Runs `action` when Escape is pressed in this view's window, whatever has the focus
        /// there. A focused text field otherwise keeps the key, and a cancel button never sees it.
        func onEscape(perform action: @escaping () -> Void) -> some View {
            background(EscapeKeyView(action: action))
        }
    }

    private struct EscapeKeyView: NSViewRepresentable {
        let action: () -> Void

        func makeNSView(context: Context) -> EscapeKeyNSView { EscapeKeyNSView() }

        func updateNSView(_ view: EscapeKeyNSView, context: Context) {
            view.action = action
        }
    }

    private final class EscapeKeyNSView: NSView {
        var action: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.handles(event) else { return event }
                self.action?()
                return nil
            }
        }

        /// An alert on this window has a window of its own, and an input method uses Escape
        /// to cancel the text it is composing.
        private func handles(_ event: NSEvent) -> Bool {
            guard event.keyCode == UInt16(kVK_Escape), let window, event.window === window else {
                return false
            }
            let modifiers = event.modifierFlags.intersection([.control, .option, .shift, .command])
            let composing = (window.firstResponder as? NSTextInputClient)?.hasMarkedText() ?? false
            return modifiers.isEmpty && !composing && window.attachedSheet == nil
        }
    }
#endif
