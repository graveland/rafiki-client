#if os(macOS)
    import AppKit
    import SwiftUI

    /// Reports the window the main shell sits in, so the app can bring it forward
    /// from a notification or the menu bar item.
    struct MainWindowReader: NSViewRepresentable {
        let onWindow: @MainActor (NSWindow?) -> Void

        func makeNSView(context: Context) -> NSView {
            let view = ReaderView()
            view.onWindow = onWindow
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {
            (view as? ReaderView)?.onWindow = onWindow
        }

        private final class ReaderView: NSView {
            var onWindow: (@MainActor (NSWindow?) -> Void)?

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                onWindow?(window)
            }
        }
    }
#endif
