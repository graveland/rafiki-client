#if os(macOS)
    import AppKit
    import RafikiKit
    import RafikiSDK
    import SwiftUI

    /// The menu bar item: the rafiki tree, with the number of questions awaiting an answer.
    struct MenuBarLabel: View {
        let model: AppModel
        @Environment(\.openWindow) private var openWindow

        var body: some View {
            let count = model.openQuestionCount
            Group {
                if count > 0 {
                    Label("\(count)", image: .menuBarIcon)
                        .labelStyle(.titleAndIcon)
                        .accessibilityLabel(Text("Rafiki, \(count) awaiting an answer"))
                } else {
                    Image(.menuBarIcon).accessibilityLabel("Rafiki")
                }
            }
            // The main window installs this too, but only once it has been open.
            .onAppear {
                model.installWindowOpeners(
                    main: { openWindow(id: "main") },
                    library: { openWindow(id: LibraryView.windowID) })
            }
        }
    }

    /// The menu bar item's menu: the oldest questions awaiting an answer, the
    /// quick prompt and the window commands.
    struct MenuBarMenu: View {
        @Bindable var model: AppModel
        @Environment(\.openWindow) private var openWindow

        var body: some View {
            let questions = QuestionMenu.awaitingQuestions(
                model.session?.questions.questions ?? [])
            if questions.isEmpty {
                Text("No questions awaiting an answer")
            } else {
                ForEach(questions, id: \.id) { question in
                    Button(QuestionDisplay.title(question)) {
                        model.openQuestionFromAlert(question.id)
                    }
                }
            }
            if let waiting = model.session?.memory.badge {
                Button("Memory approvals (\(waiting))") {
                    openLibrary(.approvals)
                }
            }
            Divider()
            Button("Quick prompt") {
                model.openQuickPrompt()
            }
            Button("Search conversations") {
                openLibrary(.search)
                model.searchRequests += 1
            }
            Button("Open Rafiki") {
                model.revealMainWindow()
            }
            Divider()
            Button("Quit") {
                NSApp.terminate(nil)
            }
        }

        private func openLibrary(_ section: LibrarySection) {
            NSApp.activate(ignoringOtherApps: true)
            model.librarySection = section
            openWindow(id: LibraryView.windowID)
        }
    }
#endif
