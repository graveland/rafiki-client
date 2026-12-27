import RafikiKit
import SwiftUI

#if os(macOS)
    import AppKit
#endif

@main struct RafikiApp: App {
    @State private var model = AppModel()

    #if os(macOS)
        @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
        @State private var updater = AppUpdater()
    #endif

    var body: some Scene {
        #if os(macOS)
            let count = model.openQuestionCount
            let servers = Array(model.servers.servers.prefix(9))
            Window("Rafiki", id: "main") {
                RootView(model: model)
            }
            .defaultSize(width: 1120, height: 720)
            .commands {
                RafikiCommands(model: model, updater: updater, servers: servers)
            }

            MenuBarExtra(
                isInserted: Binding(
                    get: { count > 0 },
                    set: { _ in }
                )
            ) {
                MenuBarMenu(model: model)
            } label: {
                Label("\(count)", image: .menuBarIcon)
                    .labelStyle(.titleAndIcon)
                    .accessibilityLabel(Text("\(count) awaiting an answer"))
            }
            .menuBarExtraStyle(.menu)

            Settings {
                SettingsView(model: model, updater: updater)
            }
        #else
            WindowGroup {
                RootView(model: model)
            }
        #endif
    }
}

#if os(macOS)
    /// Keeps the app running with its main window closed and reopens that
    /// window on a Dock click.
    @MainActor
    final class AppDelegate: NSObject, NSApplicationDelegate {
        /// Reopens and reveals the main window.
        static var reopen: (@MainActor () -> Void)?

        func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
            false
        }

        func applicationShouldHandleReopen(
            _ sender: NSApplication, hasVisibleWindows flag: Bool
        ) -> Bool {
            Self.reopen?()
            return false
        }
    }
#endif
