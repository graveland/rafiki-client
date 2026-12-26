#if os(macOS)
    import AppKit
    import SwiftUI

    extension View {
        /// Offers every key pressed in this view's window to `handler` first, whatever has the
        /// focus there, and before the menus. A focused text field otherwise keeps keys such as
        /// Escape, and a menu shortcut wins over the view. Return true to consume the key.
        func onWindowKeyDown(_ handler: @escaping (NSEvent) -> Bool) -> some View {
            background(WindowKeyView(handler: handler))
        }
    }

    private struct WindowKeyView: NSViewRepresentable {
        let handler: (NSEvent) -> Bool

        func makeNSView(context: Context) -> WindowKeyNSView { WindowKeyNSView() }

        func updateNSView(_ view: WindowKeyNSView, context: Context) {
            view.handler = handler
        }
    }

    private final class WindowKeyNSView: NSView {
        var handler: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.accepts(event), self.handler?(event) == true else { return event }
                return nil
            }
        }

        /// An alert on this window has a window of its own, and an input method needs the keys
        /// while it composes text.
        private func accepts(_ event: NSEvent) -> Bool {
            guard let window, event.window === window, window.attachedSheet == nil else { return false }
            return !((window.firstResponder as? NSTextInputClient)?.hasMarkedText() ?? false)
        }
    }
#endif
