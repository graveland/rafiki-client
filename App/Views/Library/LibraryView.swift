#if os(macOS)
    import RafikiKit
    import SwiftUI

    /// A part of the library window.
    enum LibrarySection: String, CaseIterable, Identifiable {
        case search, tasks, memory, approvals, presets, secrets

        var id: Self { self }

        var title: String {
            switch self {
            case .search: "Search"
            case .tasks: "Tasks"
            case .memory: "Memory"
            case .approvals: "Memory approvals"
            case .presets: "Presets"
            case .secrets: "Secrets"
            }
        }

        var symbol: String {
            switch self {
            case .search: "magnifyingglass"
            case .tasks: "checklist"
            case .memory: "brain"
            case .approvals: "checkmark.seal"
            case .presets: "square.stack.3d.up"
            case .secrets: "key"
            }
        }
    }

    /// The second window: everything on the server that is not a running agent.
    struct LibraryView: View {
        static let windowID = "library"

        let model: AppModel

        var body: some View {
            let section = model.librarySection
            NavigationSplitView {
                List(
                    LibrarySection.allCases,
                    selection: Binding(
                        get: { section }, set: { if let new = $0 { model.librarySection = new } })
                ) { section in
                    Label(section.title, systemImage: section.symbol)
                        .badge(section == .approvals ? model.session?.memory.badge.map { Text($0) } : nil)
                        .tag(section)
                }
                .navigationSplitViewColumnWidth(min: 140, ideal: 190, max: 240)
            } detail: {
                if let session = model.session {
                    Group {
                        switch section {
                        case .search:
                            ConversationSearchView(
                                model: model, client: session.client, onOpenAgent: openAgent,
                                onFork: { model.presentFork($0) })
                        case .tasks: TasksView(session: session, onOpenAgent: openAgent)
                        case .memory: MemoryView(model: model, session: session)
                        case .approvals:
                            MemoryReviewView(
                                model: model, review: session.memory, onOpenAgent: openAgent)
                        case .presets:
                            PresetsView(model: model)
                        case .secrets:
                            SecretsView(client: session.client)
                        }
                    }
                    .id(session.server.id)
                } else if model.isOpeningSession {
                    ProgressView()
                } else if model.needsSignIn {
                    ContentUnavailableView(
                        "Not signed in", systemImage: "person.crop.circle.badge.exclamationmark",
                        description: Text("Sign in to the server in the main window."))
                } else {
                    ContentUnavailableView("No server is open", systemImage: "server.rack")
                }
            }
            .navigationTitle(section.title)
            .navigationSubtitle(model.session?.server.displayName ?? "")
            // It can be the only window there is.
            .task { model.start() }
        }

        private func openAgent(_ id: String) {
            model.sidebar = model.servers.activeID.map(AppModel.SidebarItem.agents)
            model.selectAgent(id)
            model.revealMainWindow()
        }
    }
#endif
