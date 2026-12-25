import RafikiKit
import SwiftUI

/// Presents the question sheet for the active session. Its identity is the
/// server and the question, so a new session keeps the typed drafts.
struct QuestionSheetHost: View {
    @Bindable var model: AppModel
    let questionID: String
    let onOpenAgent: (String) -> Void

    var body: some View {
        ZStack {
            if let session = model.session {
                QuestionSheet(
                    store: session.questions,
                    startID: questionID,
                    isOnline: session.isOnline,
                    onOpenAgent: onOpenAgent,
                    onClose: { model.closeQuestion() }
                )
                .id("\(session.server.id.uuidString)/\(questionID)")
            } else {
                ContentUnavailableView("No questions", systemImage: "questionmark.circle")
            }
            SessionGateOverlay(model: model)
        }
    }
}
