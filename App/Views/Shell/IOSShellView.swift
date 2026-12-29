#if os(iOS)
    import RafikiKit
    import RafikiSDK
    import SwiftUI

    /// The iOS shell: the agent list with the open conversation above it. What waits for the person
    /// has no place of its own: a badge shows how much it is, and the toolbar menu lists it.
    struct IOSShellView: View {
        @Bindable var model: AppModel
        /// What is open below the agent, if one is.
        @State private var pushed: [Route] = []
        @State private var shellSheet: ShellSheet?

        /// Everything the list leads to is in one path: a destination that is presented beside the
        /// path hides what is pushed onto it.
        private enum Route: Hashable {
            case forYou
            case search
            case tasks
            case taskList(TaskTarget)
            case conversation(ConversationTarget)
            case approvals
            case memories
            case memory(MemoryTarget)
            case proposal(Rafiki_V1_PendingMemory)
            case agent(String)
        }

        private enum ShellSheet: Identifiable {
            case servers
            case presets
            case notifications(PushPhone)
            case about

            var id: String {
                switch self {
                case .servers: return "servers"
                case .presets: return "presets"
                case .notifications: return "notifications"
                case .about: return "about"
                }
            }
        }

        var body: some View {
            NavigationStack(path: path) {
                shellContent {
                    VStack(spacing: 0) {
                        UsageView(model: model)
                        AgentListView(model: model)
                            .id(model.servers.activeID)
                    }
                }
                .toolbar { listItems }
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .forYou: shellContent { forYouContent }
                    case .search: shellContent { searchContent }
                    case .tasks: shellContent { tasksContent }
                    case .taskList(let target): shellContent { taskListContent(target) }
                    case .conversation(let target): shellContent { conversationContent(target) }
                    case .approvals: shellContent { approvalsContent }
                    case .memories: shellContent { memoriesContent }
                    case .memory(let target): shellContent { memoryContent(target) }
                    case .proposal(let item): shellContent { proposalContent(item) }
                    case .agent(let id): transcriptDestination(id)
                    }
                }
            }
            // What is open belongs to the server it was read from.
            .onChange(of: model.servers.activeID) { _, _ in pushed = alertPath }
            .onChange(of: model.openAgent, initial: true) { _, _ in model.leaveGoneAgent() }
            // A notification can open a question while a sheet covers its place.
            .onChange(of: model.shownQuestionID) { _, id in if id != nil { shellSheet = nil } }
            .onChange(of: model.placesOpenedFromAlerts) { _, _ in
                shellSheet = nil
                pushed = alertPath
            }
            .sheet(item: $model.shownQuestion) { item in
                QuestionSheetHost(
                    model: model, questionID: item.id, asker: item.asker,
                    onOpenAgent: { agentID in
                        model.closeQuestion()
                        pushed = []
                        model.selectAgent(agentID)
                    })
            }
            .modifier(UsageFollower(model: model))
            // Not on the list, which cannot show a sheet while something is pushed above it.
            .modifier(SpawnSheet(model: model))
            .sheet(item: $shellSheet) { sheet in
                shellSheetView(sheet)
            }
        }

        /// The list of proposals when a notification wants one of them, which that list then opens.
        private var alertPath: [Route] { model.wantedProposal == nil ? [] : [.approvals] }

        private var path: Binding<[Route]> {
            Binding(
                get: { pushed + (model.selectedAgentID.map { [.agent($0)] } ?? []) },
                set: { path in
                    var agent: String?
                    if case .agent(let id) = path.last { agent = id }
                    pushed = agent == nil ? path : path.dropLast()
                    if agent != model.selectedAgentID { model.selectAgent(agent) }
                }
            )
        }

        private func shellContent<Content: View>(@ViewBuilder content: () -> Content) -> some View {
            VStack(spacing: 0) {
                SessionProblemBanner(model: model)
                OfflineBanner(cachedAt: model.session?.cachedAt)
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay {
                SessionGateOverlay(model: model)
            }
        }

        @ToolbarContentBuilder private var listItems: some ToolbarContent {
            serverItem
            questionsItem
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Toggle("Hide exited agents", isOn: $model.hidesExited)
                    Divider()
                    Button("Search") { pushed = [.search] }
                        .disabled(model.session == nil)
                    Button("Tasks") { pushed = [.tasks] }
                        .disabled(model.session == nil)
                    Button("For you") { pushed = [.forYou] }
                        .disabled(model.session == nil)
                    // Editing text of this length needs the room of an iPad.
                    if UIDevice.current.userInterfaceIdiom == .pad {
                        Button("Memory") { pushed = [.memories] }
                            .disabled(model.session == nil)
                    }
                    Button("Memory approvals\(model.session?.memory.badge.map { " (\($0))" } ?? "")") {
                        pushed = [.approvals]
                    }
                    .disabled(model.session == nil)
                    Button("Presets") { shellSheet = .presets }
                        .disabled(model.session == nil)
                    Button("Servers") { shellSheet = .servers }
                    if let phone = PhoneNotifications.shared.phone {
                        Button("Notifications") { shellSheet = .notifications(phone) }
                    }
                    Button("About") { shellSheet = .about }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("More")
            }
        }

        /// Opens the question that has waited longest, or the list when only other things wait.
        @ToolbarContentBuilder private var questionsItem: some ToolbarContent {
            if model.forYouCount > 0 {
                let badge = Button {
                    if model.openQuestionCount > 0 {
                        model.showNextQuestion()
                    } else {
                        pushed = [.forYou]
                    }
                } label: {
                    CountBadge(count: model.forYouCount)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                if #available(iOS 26, *) {
                    ToolbarItem(placement: .primaryAction) { badge }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .primaryAction) { badge }
                }
            }
        }

        @ToolbarContentBuilder private var serverItem: some ToolbarContent {
            if #available(iOS 26, *) {
                ToolbarItem(placement: .topBarLeading) { ServerPicker(model: model) }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .topBarLeading) { ServerPicker(model: model) }
            }
        }

        @ViewBuilder private var searchContent: some View {
            if let session = model.session {
                ConversationSearchView(model: model, client: session.client) { target in
                    pushed.append(.conversation(target))
                }
                .id(session.server.id)
            } else {
                ContentUnavailableView("No server is open", systemImage: "server.rack")
            }
        }

        @ViewBuilder private func conversationContent(_ target: ConversationTarget) -> some View {
            if let session = model.session {
                ConversationReaderView(
                    client: session.client, target: target, model: model,
                    onOpenAgent: { model.selectAgent($0) }, onFork: { model.presentFork($0) })
            }
        }

        @ViewBuilder private var tasksContent: some View {
            if let session = model.session {
                TasksView(session: session) { pushed.append(.taskList($0)) }
                    .id(session.server.id)
            }
        }

        @ViewBuilder private func taskListContent(_ target: TaskTarget) -> some View {
            if let session = model.session {
                TaskListPage(session: session, target: target) { model.selectAgent($0) }
            }
        }

        @ViewBuilder private var memoriesContent: some View {
            if let session = model.session {
                MemoryView(model: model, session: session) { pushed.append(.memory($0)) }
            }
        }

        @ViewBuilder private func memoryContent(_ target: MemoryTarget) -> some View {
            if let session = model.session {
                MemoryHost(browser: session.memories, target: target) { next in
                    guard let index = pushed.firstIndex(of: .memory(target)) else { return }
                    pushed.removeSubrange(index...)
                    if let next { pushed.append(.memory(.memory(next))) }
                }
                .id(target)
            }
        }

        @ViewBuilder private var approvalsContent: some View {
            if let session = model.session {
                MemoryReviewView(model: model, review: session.memory) { item in
                    pushed.append(.proposal(item))
                }
            }
        }

        @ViewBuilder private func proposalContent(_ item: Rafiki_V1_PendingMemory) -> some View {
            if let session = model.session {
                MemoryProposalView(
                    model: model, review: session.memory, item: item,
                    onOpenAgent: { model.selectAgent($0) },
                    onShow: { next in
                        guard let index = pushed.firstIndex(of: .proposal(item)) else { return }
                        pushed.removeSubrange(index...)
                        if let next { pushed.append(.proposal(next)) }
                    }
                )
                .id(item)
            }
        }

        @ViewBuilder private var forYouContent: some View {
            if let session = model.session {
                ForYouView(
                    session: session,
                    onOpenQuestion: { model.showQuestion($0) },
                    onOpenProposal: { id in
                        if let item = session.memory.items.first(where: { $0.id == id }) {
                            pushed.append(.proposal(item))
                        }
                    },
                    onOpenAgent: { model.selectAgent($0) }
                )
                .id(session.server.id)
            } else {
                ContentUnavailableView("No server is open", systemImage: "server.rack")
                    .navigationTitle("For you")
            }
        }

        @ViewBuilder private func transcriptDestination(_ agentID: String) -> some View {
            shellContent {
                if let serverID = model.servers.activeID, let composer = model.composer(for: agentID) {
                    TranscriptHostView(
                        model: model, serverID: serverID, childID: agentID, composer: composer
                    )
                    .id("\(serverID.uuidString)/\(agentID)")
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }

        @ViewBuilder private func shellSheetView(_ sheet: ShellSheet) -> some View {
            switch sheet {
            case .servers:
                ServersSheetView(model: model)
            case .presets:
                NavigationStack {
                    PresetsView(model: model)
                        .navigationTitle("Presets")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { shellSheet = nil }
                            }
                        }
                }
            case .notifications(let phone):
                NotificationSettingsView(model: model, phone: phone)
            case .about:
                AboutView()
            }
        }
    }

    /// Keeps the editor of a new memory while its screen is open.
    private struct MemoryHost: View {
        let browser: MemoryBrowser
        /// Leaves this screen, for the memory with this name if there is one.
        let onLeave: (String?) -> Void
        @State private var editor: MemoryEditor

        init(browser: MemoryBrowser, target: MemoryTarget, onLeave: @escaping (String?) -> Void) {
            self.browser = browser
            self.onLeave = onLeave
            let editor =
                switch target {
                case .memory(let path): browser.editor(for: path)
                case .new(let below): browser.newMemory(below: below)
                }
            _editor = State(initialValue: editor)
        }

        var body: some View {
            MemoryEditorView(
                editor: editor,
                onChanged: { old, new in
                    onLeave(new)
                    Task { await browser.changed(old, to: new) }
                },
                onCancelNew: { onLeave(nil) })
        }
    }
#endif
