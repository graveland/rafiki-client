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
                    waiting: agent.flatMap { waiting(for: $0, in: session, transcript: transcript) },
                    tasks: agent.flatMap { tasks(of: $0, in: session) },
                    context: agent.flatMap { context(for: $0, in: session) },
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
        .task(id: "\(openKey)/tasks") {
            if let own = taskScope(childID) { await model.session?.tasks.showList(own) }
        }
        .task(id: "\(openKey)/\(parentID ?? "")") {
            if let parent = parentID.flatMap(taskScope) { await model.session?.tasks.showList(parent) }
        }
        .task(id: contextKey) {
            await model.session?.agents.loadContext(childID)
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

    private func waiting(
        for agent: Agent, in session: ServerSession, transcript: TranscriptSession
    ) -> Waiting? {
        guard agent.display == .waiting else { return nil }
        var work: [PendingWork] = []
        var busy: [Agent] = []
        var open: (() -> Void)?
        switch agent.waitingOn {
        case "job": work = PendingWork.jobs(in: transcript.transcript.held, now: .now)
        case "schedule": work = PendingWork.schedules(in: transcript.transcript.held, now: .now)
        case "children":
            busy = session.agents.tree.descendants(of: childID)
                .filter { $0.display != .idle && $0.display != .exited }
        case "question":
            if let question = awaiting.first {
                open = { model.showQuestion(question.id, asker: childID) }
            }
        case "operator": open = { model.requestEdit(agent) }
        default: break
        }
        return AgentRowText.waiting(for: agent, busy: busy, jobs: work.count).map {
            Waiting(text: $0, work: work, agents: busy, open: open, openAgent: model.selectAgent)
        }
    }

    private var parentID: String? { model.session?.agents.tree.agent(childID)?.parentID }

    /// A side conversation has no list, and its ID is no name for one.
    private func taskScope(_ id: String) -> String? {
        id.contains(":") ? nil : TaskLedger.scope(ofAgent: id)
    }

    private func tasks(of agent: Agent, in session: ServerSession) -> ConversationTasks? {
        guard let scope = taskScope(agent.id) else { return nil }
        let parent = agent.parentID.flatMap(taskScope).flatMap { session.tasks.lists[$0] }
        return ConversationTasks(
            own: session.tasks.lists[scope], parent: parent,
            parentTitle: agent.parentID.flatMap { session.agents.tree.agent($0)?.title } ?? "",
            given: parent?.task(givenTo: agent.id)?.handle, people: session.taskPeople,
            openAgent: { model.selectAgent($0) })
    }

    private func context(for agent: Agent, in session: ServerSession) -> ContextInfo? {
        guard let usage = ContextUsage(agent) else { return nil }
        return ContextInfo(
            usage: usage, cost: AgentRowText.costText(agent.costUSD),
            compact: { Task { await model.compact(agent) } }, clear: { model.requestClear(agent) },
            makeBreakdown: {
                let store = ContextBreakdownStore(client: session.client)
                store.load(childID: agent.id)
                return store
            },
            claudeTools: claudeTools(for: agent, in: session))
    }

    /// What the context breakdown needs to change a claude agent's own tools.
    private func claudeTools(for agent: Agent, in session: ServerSession) -> ClaudeToolsContext? {
        guard agent.kind == "claude", !agent.isNative else { return nil }
        return ClaudeToolsContext(
            isExited: AgentRowText.isExited(agent),
            makeStore: {
                let store = ClaudeToolStore(client: session.client)
                store.load(childID: agent.id)
                return store
            },
            makeForm: { model.claudeToolsForm(for: agent) })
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

    /// The agent is in the list only once the server has answered.
    private var contextKey: String {
        "\(openKey)/\(model.session?.agents.tree.agent(childID) != nil)"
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
