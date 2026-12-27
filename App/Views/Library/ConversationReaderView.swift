import RafikiKit
import RafikiSDK
import SwiftUI

/// A stored conversation, opened at the passage that was found.
struct ConversationReaderView: View {
    let target: ConversationTarget
    let model: AppModel
    /// Shows the conversation's agent. Offered while the agent is in the list.
    let onOpenAgent: (String) -> Void
    /// Starts a new agent that continues the conversation.
    let onFork: (ForkSource) -> Void
    @State private var reader: ConversationReader
    @State private var composer: Composer
    @State private var forkProblem: String?
    @State private var isForking = false

    init(
        client: RafikiClient, target: ConversationTarget, model: AppModel,
        onOpenAgent: @escaping (String) -> Void, onFork: @escaping (ForkSource) -> Void
    ) {
        self.target = target
        self.model = model
        self.onOpenAgent = onOpenAgent
        self.onFork = onFork
        _reader = State(initialValue: ConversationReader(client: client, target: target))
        _composer = State(initialValue: Composer(client: client, childID: ""))
    }

    private var agent: Agent? {
        target.childID.flatMap { model.session?.agents.tree.agent($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
                HStack(spacing: 8) {
                    Text(target.title).font(.headline).lineLimit(1)
                    Spacer(minLength: 8)
                    if isForking { ProgressView().controlSize(.small) }
                    agentButton
                    forkButton
                }
                .padding(.horizontal)
                .frame(height: 44)
            #endif
            if let error = forkProblem ?? reader.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 6)
            }
            if reader.isOpen {
                TranscriptScreen(
                    childID: target.conversationID,
                    blocks: reader.blocks.filter {
                        TranscriptFormat.isShown(injectedKind: $0.injectedKind)
                    },
                    phase: .stopped, hasOlder: reader.hasOlder, isLoadingOlder: reader.isLoading,
                    loadOlder: { try await reader.loadOlder() }, composer: composer, isOnline: true,
                    isExited: true, isWorking: false, isCompacting: false, isReadOnly: true,
                    failure: nil, resumesAt: nil, waiting: nil, context: nil, onResume: {},
                    opensAt: reader.matchID,
                    loadNewer: reader.hasNewer ? { await reader.loadNewer() } : nil,
                    onFork: target.fork == nil ? nil : { fork(at: $0) })
            } else if reader.error == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer(minLength: 0)
            }
        }
        .task { await reader.open() }
        #if os(iOS)
            .navigationTitle(target.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        agentButton
                        forkButton
                    } label: {
                        Image(systemName: "ellipsis.circle").accessibilityLabel("More")
                    }
                    .disabled(agent == nil && target.fork == nil)
                }
            }
        #endif
    }

    /// Continues from the last finished turn. A row's own button continues from there.
    @ViewBuilder private var forkButton: some View {
        if let fork = target.fork {
            Button("Fork", systemImage: "arrow.triangle.branch") { onFork(fork) }
                .help("Start a new agent that continues this conversation")
        }
    }

    private func fork(at blockID: String) {
        guard !isForking else { return }
        isForking = true
        forkProblem = nil
        Task {
            defer { isForking = false }
            do {
                if let point = try await reader.forkPoint(at: blockID) {
                    onFork(point)
                } else {
                    forkProblem = "The server cannot fork at this message. Fork from the end instead."
                }
            } catch {
                forkProblem = error.localizedDescription
            }
        }
    }

    @ViewBuilder private var agentButton: some View {
        if let agent {
            Button("Open agent") { onOpenAgent(agent.id) }
        }
    }
}
