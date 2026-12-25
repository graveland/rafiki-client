#if os(macOS)
    import RafikiKit
    import SwiftUI

    /// The question sheet inside the floating popup panel. Its identity is the
    /// server and the question, so a new session keeps the typed drafts. The
    /// last session's store is held while a replacement opens, so the sheet is
    /// not torn down in between.
    struct QuestionPopupView: View {
        @Bindable var model: AppModel
        let questionID: String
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
                        isOnline: shownOnline,
                        onOpenAgent: { agentID in
                            model.openAgentFromQuestionPopup(agentID)
                        },
                        onClose: { model.hideQuestionPopup() },
                        onTypedTextChange: { model.mac.setPopupHasTypedText($0) },
                        confirmsOpenAgent: false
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
                    get: { model.mac.pendingPopupDiscard != nil },
                    set: { presented in
                        if !presented { model.mac.cancelPopupDiscard() }
                    }
                ),
                presenting: model.mac.pendingPopupDiscard
            ) { action in
                Button("Discard", role: .destructive) {
                    model.mac.confirmPopupDiscard(action)
                }
                Button("Cancel", role: .cancel) {
                    model.mac.cancelPopupDiscard()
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
#endif
