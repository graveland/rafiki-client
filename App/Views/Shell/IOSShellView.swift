#if os(iOS)
    import RafikiKit
    import SwiftUI

    /// The iOS shell: the agent list with the open conversation above it. Questions have no place
    /// of their own: a badge shows while some await an answer, and the toolbar menu lists them.
    struct IOSShellView: View {
        @Bindable var model: AppModel
        @State private var showsQuestions = false
        @State private var shellSheet: ShellSheet?

        private enum ShellSheet: Identifiable {
            case servers
            case presets
            case about

            var id: String {
                switch self {
                case .servers: return "servers"
                case .presets: return "presets"
                case .about: return "about"
                }
            }
        }

        var body: some View {
            NavigationStack(path: agentsPath) {
                shellContent {
                    VStack(spacing: 0) {
                        UsageView(model: model)
                        AgentListView(model: model)
                            .id(model.servers.activeID)
                    }
                }
                .toolbar { listItems }
                .navigationDestination(for: String.self) { agentID in
                    transcriptDestination(agentID)
                }
                .navigationDestination(isPresented: $showsQuestions) {
                    shellContent { questionsContent }
                }
            }
            .sheet(item: $model.shownQuestion) { item in
                QuestionSheetHost(
                    model: model, questionID: item.id, asker: item.asker,
                    onOpenAgent: { agentID in
                        model.closeQuestion()
                        showsQuestions = false
                        model.selectAgent(agentID)
                    })
            }
            .modifier(UsageFollower(model: model))
            .sheet(item: $shellSheet) { sheet in
                shellSheetView(sheet)
            }
        }

        private var agentsPath: Binding<[String]> {
            Binding(
                get: { model.selectedAgentID.map { [$0] } ?? [] },
                set: { path in model.selectAgent(path.last) }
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
                    Button("Questions") { showsQuestions = true }
                        .disabled(model.session == nil)
                    Button("Presets") { shellSheet = .presets }
                        .disabled(model.session == nil)
                    Button("Servers") { shellSheet = .servers }
                    Button("About") { shellSheet = .about }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("More")
            }
        }

        /// Opens the question that has waited longest.
        @ToolbarContentBuilder private var questionsItem: some ToolbarContent {
            if model.openQuestionCount > 0 {
                let badge = Button {
                    model.showNextQuestion()
                } label: {
                    CountBadge(count: model.openQuestionCount)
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

        @ViewBuilder private var questionsContent: some View {
            if let session = model.session {
                QuestionQueueView(
                    store: session.questions, isOnline: session.isOnline,
                    onOpen: { id in model.showQuestion(id) }
                )
                .id(session.server.id)
            } else {
                ContentUnavailableView("No questions", systemImage: "questionmark.circle")
                    .navigationTitle("Questions")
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
            case .about:
                AboutView()
            }
        }
    }
#endif
