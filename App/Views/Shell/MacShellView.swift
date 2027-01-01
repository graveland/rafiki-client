#if os(macOS)
    import RafikiKit
    import SwiftUI

    /// The macOS three column shell: servers, their agents or what waits for the person, transcript. The servers
    /// start hidden; the toolbar button shows them.
    struct MacShellView: View {
        @Bindable var model: AppModel
        @State private var columnVisibility: NavigationSplitViewVisibility = .doubleColumn
        @State private var pendingServerActivation: UUID?

        private var selectedServerID: UUID? { model.sidebar?.serverID }

        private var showsForYou: Bool {
            if case .forYou = model.sidebar { return true }
            return false
        }

        var body: some View {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                ServerSidebarView(model: model, isShown: columnVisibility == .all)
                    .navigationSplitViewColumnWidth(min: 200, ideal: 240)
            } content: {
                contentColumn
                    .navigationSplitViewColumnWidth(min: 240, ideal: 300)
            } detail: {
                detailColumn
                    .navigationSplitViewColumnWidth(min: 420, ideal: 520)
            }
            .onAppear {
                if model.sidebar == nil {
                    model.sidebar = model.servers.activeID.map(AppModel.SidebarItem.agents)
                }
            }
            .onChange(of: model.servers.activeID) { _, newID in
                pendingServerActivation = nil
                if newID == nil || newID != selectedServerID {
                    model.sidebar = newID.map(AppModel.SidebarItem.agents)
                }
            }
            .onChange(of: selectedServerID) { _, newValue in
                if let id = newValue, model.servers.activeID != id {
                    if model.mac.popupHasTypedText {
                        pendingServerActivation = id
                    } else {
                        model.activate(id)
                    }
                }
            }
            .onChange(of: model.openAgent, initial: true) { _, _ in model.leaveGoneAgent() }
            .onWindowKeyDown { event in
                guard event.type == .keyDown else { return false }
                // The sign-in over the window has text fields of its own.
                guard model.gate == .none else {
                    model.cancelEndPrompt()
                    return false
                }
                if model.endPrompt != nil {
                    return model.answerEndPrompt(WindowKeyboard.press(event))
                }
                guard let key = WindowKeyboard.key(event),
                    let action = PaneKey.action(
                        for: key, in: model.agentListHasKeyboard ? .agentList : .messageBox)
                else { return false }
                // A letter held down is one verb, not one per repeat.
                if !event.isARepeat { model.performPaneAction(action) }
                return true
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) {
                model.windowLostKeyboard($0.object as? NSWindow)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
                model.windowGotKeyboard($0.object as? NSWindow)
            }
            .onChange(of: model.agentToOpen, initial: true) { _, agent in
                if let agent { model.openAgentToOpen(agent) }
            }
            .onChange(of: model.openSpawn != nil) { _, hasSpawn in
                if hasSpawn, let id = model.servers.activeID {
                    model.sidebar = .agents(id)
                }
            }
            .modifier(UsageFollower(model: model))
            .sheet(isPresented: $model.showsAbout) {
                AboutView()
            }
            .alert(
                QuestionTypedText.discardTitle,
                isPresented: Binding(
                    get: { pendingServerActivation != nil },
                    set: { presented in
                        if !presented { cancelPendingServerActivation() }
                    }
                ),
                presenting: pendingServerActivation
            ) { id in
                Button("Discard", role: .destructive) {
                    pendingServerActivation = nil
                    model.hideQuestionPopup()
                    model.activate(id)
                }
                Button("Cancel", role: .cancel) {
                    cancelPendingServerActivation()
                }
            } message: { _ in
                Text(QuestionTypedText.discardMessage)
            }
        }

        private func cancelPendingServerActivation() {
            pendingServerActivation = nil
            model.sidebar = model.servers.activeID.map(AppModel.SidebarItem.agents)
        }

        @ViewBuilder private var contentColumn: some View {
            VStack(spacing: 0) {
                Divider()
                if let selectedServerID, let session = model.session,
                    session.server.id != selectedServerID
                {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if showsForYou {
                    if let session = model.session {
                        ForYouView(
                            session: session,
                            onOpenQuestion: { model.showQuestion($0) },
                            onOpenProposal: { _ in model.mac.openApprovals() },
                            onOpenAgent: { model.selectAgent($0) }
                        )
                        .id(session.server.id)
                    } else {
                        ContentUnavailableView(
                            "No server is open", systemImage: "server.rack")
                    }
                } else {
                    AgentListView(model: model)
                        .id(model.servers.activeID)
                }
            }
            .sheet(item: $model.shownQuestion) { item in
                QuestionSheetHost(
                    model: model, questionID: item.id, asker: item.asker,
                    onOpenAgent: { agentID in
                        model.closeQuestion()
                        model.selectAgent(agentID)
                        model.sidebar = model.servers.activeID.map(AppModel.SidebarItem.agents)
                    }
                )
                .frame(minWidth: 980, idealWidth: 1100, minHeight: 520, idealHeight: 750)
            }
        }

        private var showsTranscript: Bool {
            guard let serverID = model.servers.activeID, let agentID = model.selectedAgentID,
                model.composer(for: agentID) != nil
            else { return false }
            return selectedServerID == nil || selectedServerID == serverID
        }

        @ViewBuilder private var detailColumn: some View {
            VStack(spacing: 0) {
                if let prompt = model.endPrompt {
                    EndPromptBar(
                        prompt: prompt, onAnswer: { model.answerEndPrompt($0) },
                        onCancel: { model.cancelEndPrompt() })
                }
                SessionProblemBanner(model: model)
                OfflineBanner(cachedAt: model.session?.cachedAt)
                detailContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay {
                SessionGateOverlay(model: model)
            }
            .toolbar {
                // An open transcript draws it itself, after its title.
                if !showsTranscript, !model.usage.windows(now: .now).isEmpty {
                    ToolbarItem(placement: .primaryAction) { UsageView(model: model) }
                }
            }
        }

        @ViewBuilder private var detailContent: some View {
            if let serverID = model.servers.activeID, let agentID = model.selectedAgentID,
                let composer = model.composer(for: agentID),
                selectedServerID == nil || selectedServerID == serverID
            {
                TranscriptHostView(
                    model: model, serverID: serverID, childID: agentID, composer: composer
                )
                .id("\(serverID.uuidString)/\(agentID)")
            } else if selectedServerID != nil, model.session?.server.id != selectedServerID {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if showsForYou {
                ContentUnavailableView {
                    Label("For you", systemImage: "tray")
                } description: {
                    Text("Choose what to open from the list.")
                }
            } else {
                ContentUnavailableView {
                    Label("Select an agent", systemImage: "person.crop.circle")
                } description: {
                    Text("Pick an agent to read its transcript.")
                }
            }
        }
    }
#endif
