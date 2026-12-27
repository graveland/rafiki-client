#if os(iOS)
    import RafikiKit
    import SwiftUI

    /// The iOS shell: Agents and Questions tabs, with servers, presets and About
    /// from the toolbar menu.
    struct IOSShellView: View {
        @Bindable var model: AppModel
        @State private var tab: Tab = .agents
        @State private var shellSheet: ShellSheet?

        private enum Tab: Hashable {
            case agents
            case questions
        }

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
            TabView(selection: $tab) {
                NavigationStack(path: agentsPath) {
                    tabContent {
                        VStack(spacing: 0) {
                            UsageView(model: model)
                            AgentListView(model: model)
                                .id(model.servers.activeID)
                        }
                    }
                    .navigationDestination(for: String.self) { agentID in
                        transcriptDestination(agentID)
                    }
                }
                .tabItem {
                    Label("Agents", systemImage: "person.3")
                }
                .tag(Tab.agents)

                NavigationStack {
                    tabContent {
                        questionsContent
                    }
                }
                .tabItem {
                    Label("Questions", systemImage: "questionmark.bubble")
                }
                .badge(model.openQuestionCount)
                .tag(Tab.questions)
            }
            .sheet(item: $model.shownQuestion) { item in
                QuestionSheetHost(
                    model: model, questionID: item.id, asker: item.asker,
                    onOpenAgent: { agentID in
                        model.closeQuestion()
                        model.selectAgent(agentID)
                        tab = .agents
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

        private func tabContent<Content: View>(@ViewBuilder content: () -> Content) -> some View {
            shellContent(content: content)
                .toolbar {
                    serverItem
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            Button("Servers") { shellSheet = .servers }
                            Button("Presets") { shellSheet = .presets }
                                .disabled(model.session == nil)
                            Button("About") { shellSheet = .about }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("Servers, presets and About")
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
