#if os(macOS)
    import AppKit
    import RafikiKit
    import RafikiSDK
    import SwiftUI

    /// The menu bar item's menu: the oldest questions awaiting an answer, the
    /// quick prompt and the window commands.
    struct MenuBarMenu: View {
        @Bindable var model: AppModel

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
            Divider()
            Button("Quick prompt") {
                model.openQuickPrompt()
            }
            Button("Open Rafiki") {
                model.revealMainWindow()
            }
            Divider()
            Button("Quit") {
                NSApp.terminate(nil)
            }
        }
    }
#endif
