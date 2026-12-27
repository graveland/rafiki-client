import RafikiKit
import RafikiSDK
import SwiftUI

/// Opens the transcript of one child on the current session and keeps it open
/// across a replacement of that session.
struct TranscriptHostView: View {
    let model: AppModel
    let serverID: UUID
    let childID: String
    let composer: Composer
    @State private var transcript: TranscriptSession?

    var body: some View {
        Group {
            if let session = model.session, session.server.id == serverID, let transcript {
                let agent = session.agents.tree.agent(childID)
                TranscriptView(
                    session: transcript,
                    composer: composer,
                    isOnline: session.isOnline,
                    isExited: agent.map { AgentRowText.isExited($0) } ?? false,
                    isWorking: agent.map { AgentRowText.isWorking($0) } ?? false,
                    isCompacting: agent?.status == "compacting",
                    isReadOnly: agent?.isNative ?? false,
                    failure: agent.flatMap { AgentRowText.failure(for: $0) },
                    resumesAt: agent.flatMap { RateLimitPause.resumeAt(for: $0) },
                    waiting: agent.flatMap { agent in
                        AgentRowText.waiting(
                            for: agent,
                            busy: session.agents.tree.descendants(of: childID)
                                .filter { $0.display != .idle && $0.display != .exited })
                    },
                    onResume: {
                        if let agent {
                            Task { await model.resume(agent) }
                        }
                    })
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(agentTitle)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        #else
            .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        #endif
        .toolbar {
            questionsItem
            if let session = model.session, let agent = session.agents.tree.agent(childID),
                !agent.isNative
            {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        AgentActionsMenu(model: model, agent: agent)
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Agent actions")
                }
            }
        }
        #if os(macOS)
            .toolbar { titleItem }
        #endif
        .task(id: openKey) {
            await openTranscript()
        }
        .onDisappear {
            if model.session?.server.id == serverID {
                model.session?.closeTranscript(childID)
            }
        }
    }

    #if os(macOS)
        /// An empty item would still draw a divider.
        private var hasUsage: Bool { !model.usage.windows(now: .now).isEmpty }

        /// The window's title belongs to the agent list, so the conversation names itself.
        @ToolbarContentBuilder private var titleItem: some ToolbarContent {
            let title = Text(agentTitle)
                .font(.headline)
                .lineLimit(1)
                .padding(.horizontal, 6)
            if #available(macOS 26, *) {
                ToolbarItem(placement: .primaryAction) { title }
                    .sharedBackgroundVisibility(.hidden)
                ToolbarSpacer(.flexible, placement: .primaryAction)
                if hasUsage { ToolbarItem(placement: .primaryAction) { UsageView(model: model) } }
            } else {
                ToolbarItem(placement: .primaryAction) { title }
                if hasUsage { ToolbarItem(placement: .primaryAction) { UsageView(model: model) } }
            }
        }
    #endif

    @ToolbarContentBuilder private var questionsItem: some ToolbarContent {
        if let first = awaiting.first {
            let badge = Button {
                model.showQuestion(first.id, asker: childID)
            } label: {
                CountBadge(count: awaiting.count)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            if #available(iOS 26, macOS 26, *) {
                ToolbarItem(placement: .primaryAction) { badge }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .primaryAction) { badge }
            }
        }
    }

    /// What this agent waits on the operator to answer.
    private var awaiting: [Rafiki_V1_Question] {
        QuestionPages.awaiting(from: childID, in: model.session?.questions.questions ?? [])
    }

    private var agentTitle: String {
        model.session?.agents.tree.agent(childID)?.title ?? "Transcript"
    }

    private var openKey: String {
        let sessionKey = model.session.map { "\(ObjectIdentifier($0))" } ?? "none"
        return "\(serverID.uuidString)/\(childID)/\(sessionKey)"
    }

    private func openTranscript() async {
        guard let session = model.session, session.server.id == serverID else {
            transcript = nil
            return
        }
        let opened = await session.openTranscript(childID)
        guard !Task.isCancelled else { return }
        transcript = opened
    }
}
