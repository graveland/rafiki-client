#if os(macOS)
    import RafikiKit
    import SwiftUI

    /// The macOS three column shell: servers, their agents or questions, transcript.
    struct MacShellView: View {
        @Bindable var model: AppModel
        @State private var columnVisibility: NavigationSplitViewVisibility = .all
        @State private var showingAbout = false
        @State private var pendingServerActivation: UUID?

        private var selectedServerID: UUID? { model.sidebar?.serverID }

        private var showsQuestions: Bool {
            if case .questions = model.sidebar { return true }
            return false
        }

        var body: some View {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                ServerSidebarView(model: model)
                    .navigationSplitViewColumnWidth(min: 200, ideal: 240)
            } content: {
                contentColumn
                    .navigationSplitViewColumnWidth(min: 240, ideal: 300)
            } detail: {
                detailColumn
                    .navigationSplitViewColumnWidth(min: 420, ideal: 520)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingAbout = true
                    } label: {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("About Rafiki")
                }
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
            .onChange(of: model.openSpawn != nil) { _, hasSpawn in
                if hasSpawn, let id = model.servers.activeID {
                    model.sidebar = .agents(id)
                }
            }
            .sheet(isPresented: $showingAbout) {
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
            Group {
                if let selectedServerID, let session = model.session,
                    session.server.id != selectedServerID
                {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if showsQuestions {
                    if let session = model.session {
                        QuestionQueueView(
                            store: session.questions, isOnline: session.isOnline,
                            onOpen: { id in model.showQuestion(id) }
                        )
                        .id(session.server.id)
                    } else {
                        ContentUnavailableView(
                            "No questions", systemImage: "questionmark.circle")
                    }
                } else {
                    AgentListView(model: model)
                        .id(model.servers.activeID)
                }
            }
            .sheet(item: $model.shownQuestion) { item in
                QuestionSheetHost(
                    model: model, questionID: item.id,
                    onOpenAgent: { agentID in
                        model.closeQuestion()
                        model.selectAgent(agentID)
                        model.sidebar = model.servers.activeID.map(AppModel.SidebarItem.agents)
                    }
                )
                .frame(minWidth: 640, minHeight: 480)
            }
        }

        @ViewBuilder private var detailColumn: some View {
            VStack(spacing: 0) {
                SessionProblemBanner(model: model)
                OfflineBanner(cachedAt: model.session?.cachedAt)
                detailContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay {
                SessionGateOverlay(model: model)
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
            } else if showsQuestions {
                ContentUnavailableView {
                    Label("Questions", systemImage: "questionmark.bubble")
                } description: {
                    Text("Choose a question from the queue.")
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
