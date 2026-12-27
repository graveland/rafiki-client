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
            let servers = Array(model.servers.servers.prefix(9))
            Window("Rafiki", id: "main") {
                RootView(model: model)
            }
            .defaultSize(width: 1120, height: 720)
            // With a menu bar item always there, SwiftUI may start the app without a window.
            .defaultLaunchBehavior(.presented)
            .commands {
                RafikiCommands(model: model, updater: updater, servers: servers)
            }

            WindowGroup("Library", id: LibraryView.windowID, for: LibrarySection.self) { $section in
                LibraryView(model: model, section: $section)
            } defaultValue: {
                .search
            }
            .defaultSize(width: 1100, height: 720)
            .defaultLaunchBehavior(.suppressed)

            MenuBarExtra {
                MenuBarMenu(model: model)
            } label: {
                MenuBarLabel(model: model)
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
