#if os(macOS)
    import RafikiKit
    import SwiftUI

    /// A part of the library window. It is also what tells one open window from another.
    enum LibrarySection: String, CaseIterable, Codable, Identifiable {
        case search, presets

        var id: Self { self }

        var title: String {
            switch self {
            case .search: "Search"
            case .presets: "Presets"
            }
        }

        var symbol: String {
            switch self {
            case .search: "magnifyingglass"
            case .presets: "square.stack.3d.up"
            }
        }
    }

    /// The second window: everything on the server that is not a running agent.
    struct LibraryView: View {
        static let windowID = "library"

        let model: AppModel
        @Binding var section: LibrarySection

        var body: some View {
            NavigationSplitView {
                List(
                    LibrarySection.allCases,
                    selection: Binding(get: { section }, set: { if let new = $0 { section = new } })
                ) { section in
                    Label(section.title, systemImage: section.symbol).tag(section)
                }
                .navigationSplitViewColumnWidth(min: 140, ideal: 170, max: 240)
            } detail: {
                if let session = model.session {
                    Group {
                        switch section {
                        case .search:
                            ConversationSearchView(model: model, client: session.client) { agentID in
                                model.sidebar = .agents(session.server.id)
                                model.selectAgent(agentID)
                                model.revealMainWindow()
                            }
                        case .presets:
                            PresetsView(model: model)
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
    }
#endif
