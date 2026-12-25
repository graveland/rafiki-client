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

    /// Calls `onClose` when the window holding the view closes.
    struct WindowCloseReader: NSViewRepresentable {
        let onClose: @MainActor () -> Void

        func makeCoordinator() -> Coordinator {
            Coordinator(onClose: onClose)
        }

        func makeNSView(context: Context) -> NSView {
            let view = WindowCloseView()
            let coordinator = context.coordinator
            view.onWindowChange = { window in
                coordinator.observe(window)
            }
            return view
        }

        func updateNSView(_ view: NSView, context: Context) {
            context.coordinator.onClose = onClose
        }

        @MainActor final class Coordinator {
            var onClose: @MainActor () -> Void
            private var observer: NSObjectProtocol?
            private weak var observedWindow: NSWindow?

            init(onClose: @escaping @MainActor () -> Void) {
                self.onClose = onClose
            }

            func observe(_ window: NSWindow?) {
                guard window !== observedWindow else { return }
                if let observer {
                    NotificationCenter.default.removeObserver(observer)
                }
                observer = nil
                observedWindow = window
                guard let window else { return }
                observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.onClose()
                    }
                }
            }

            isolated deinit {
                if let observer {
                    NotificationCenter.default.removeObserver(observer)
                }
            }
        }

        private final class WindowCloseView: NSView {
            var onWindowChange: (@MainActor (NSWindow?) -> Void)?

            override func viewDidMoveToWindow() {
                super.viewDidMoveToWindow()
                onWindowChange?(window)
            }
        }
    }
#endif
