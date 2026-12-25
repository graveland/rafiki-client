#if os(macOS)
    import SwiftUI

    /// The standard menu commands with their shortcuts.
    struct RafikiCommands: Commands {
        let model: AppModel

        var body: some Commands {
            CommandGroup(replacing: .newItem) {
                Button("New agent") {
                    model.presentSpawn()
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(!model.canSpawn)
            }
            CommandMenu("Questions") {
                Button("Next question") {
                    model.showNextQuestion()
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!model.canShowNextQuestion)
            }
            CommandMenu("Agent") {
                Button("Stop turn") {
                    model.stopTurn()
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!model.canStopTurn)
            }
        }
    }
#endif
