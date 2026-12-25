import RafikiKit
import SwiftUI

@main struct RafikiApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        #if os(macOS)
            let count = model.openQuestionCount
            Window("Rafiki", id: "main") {
                RootView(model: model)
            }
            .defaultSize(width: 1120, height: 720)
            .commands {
                RafikiCommands(model: model)
            }

            MenuBarExtra(
                isInserted: Binding(
                    get: { count > 0 },
                    set: { _ in }
                )
            ) {
                MenuBarMenu(model: model)
            } label: {
                Text("\(count)")
                    .accessibilityLabel(Text("\(count) awaiting an answer"))
            }
            .menuBarExtraStyle(.menu)

            Settings {
                SettingsView(model: model)
            }
        #else
            WindowGroup {
                RootView(model: model)
            }
        #endif
    }
}
