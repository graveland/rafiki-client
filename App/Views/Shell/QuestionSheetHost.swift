import RafikiKit
import SwiftUI

/// Presents the question sheet for the active session. Its identity is the
/// server and the question, so a new session keeps the typed drafts. The last
/// session's store is held while a replacement opens, so the sheet is not
/// torn down in between.
struct QuestionSheetHost: View {
    @Bindable var model: AppModel
    let questionID: String
    let asker: String?
    let onOpenAgent: (String) -> Void
    @State private var held: HeldQuestionSession?

    private struct HeldQuestionSession {
        let serverID: UUID
        let store: QuestionStore
        let isOnline: Bool
    }

    private var shownServerID: UUID? {
        model.session?.server.id ?? held?.serverID
    }

    private var shownStore: QuestionStore? {
        model.session?.questions ?? held?.store
    }

    private var shownOnline: Bool {
        model.session?.isOnline ?? held?.isOnline ?? false
    }

    var body: some View {
        ZStack {
            if let store = shownStore, let serverID = shownServerID {
                QuestionSheet(
                    store: store,
                    startID: questionID,
                    asker: asker,
                    isOnline: shownOnline,
                    onOpenAgent: onOpenAgent,
                    onClose: { model.closeQuestion() },
                    onTypedTextChange: { model.setShownQuestionTypedText($0) }
                )
                .id("\(serverID.uuidString)/\(questionID)")
            } else {
                ContentUnavailableView("No questions", systemImage: "questionmark.circle")
            }
            SessionGateOverlay(model: model)
        }
        .onAppear { holdSession() }
        .onChange(of: model.session != nil) { _, _ in holdSession() }
        .alert(
            QuestionTypedText.discardTitle,
            isPresented: Binding(
                get: { model.pendingQuestionReplacement != nil },
                set: { presented in
                    if !presented { model.cancelQuestionReplacement() }
                }
            ),
            presenting: model.pendingQuestionReplacement
        ) { id in
            Button("Discard", role: .destructive) {
                model.confirmQuestionReplacement(id)
            }
            Button("Cancel", role: .cancel) {
                model.cancelQuestionReplacement()
            }
        } message: { _ in
            Text(QuestionTypedText.discardMessage)
        }
    }

    private func holdSession() {
        guard let session = model.session else { return }
        held = HeldQuestionSession(
            serverID: session.server.id,
            store: session.questions,
            isOnline: session.isOnline)
    }
}
