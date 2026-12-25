#if os(macOS)
    import RafikiKit
    import SwiftUI

    /// The macOS three column shell: servers and Questions, agents, transcript.
    struct MacShellView: View {
        @Bindable var model: AppModel
        @Environment(\.openWindow) private var openWindow
        @State private var selection: SidebarSelection?
        @State private var columnVisibility: NavigationSplitViewVisibility = .all
        @State private var showingAbout = false
        @State private var pendingServerActivation: UUID?

        enum SidebarSelection: Hashable {
            case server(UUID)
            case questions
        }

        private var selectedServerID: UUID? {
            if case .server(let id) = selection { return id }
            return nil
        }

        var body: some View {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                ServerSidebarView(model: model, selection: $selection)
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
                model.installWindowOpener { openWindow(id: "main") }
                if selection == nil {
                    selection = model.servers.activeID.map(SidebarSelection.server)
                }
            }
            .background(
                MainWindowReader { window in
                    model.attachMainWindow(window)
                }
            )
            .onChange(of: model.servers.activeID) { _, newID in
                pendingServerActivation = nil
                selection = newID.map(SidebarSelection.server)
            }
            .onChange(of: selection) { _, newValue in
                if case .server(let id) = newValue, model.servers.activeID != id {
                    if model.mac.popupHasTypedText {
                        pendingServerActivation = id
                    } else {
                        model.activate(id)
                    }
                }
            }
            .onChange(of: model.openSpawn != nil) { _, hasSpawn in
                if hasSpawn, let id = model.servers.activeID, selection != .server(id) {
                    selection = .server(id)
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
            selection = model.servers.activeID.map(SidebarSelection.server)
        }

        @ViewBuilder private var contentColumn: some View {
            Group {
                if let selectedServerID, let session = model.session,
                    session.server.id != selectedServerID
                {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if selection == .questions {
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
                        selection = model.servers.activeID.map(SidebarSelection.server)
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
            } else if selection == .questions {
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
