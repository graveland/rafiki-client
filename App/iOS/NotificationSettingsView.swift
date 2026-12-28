#if os(iOS)
    import RafikiKit
    import SwiftUI

    /// Which servers may send notifications to this phone.
    struct NotificationSettingsView: View {
        let model: AppModel
        let phone: PushPhone
        @Environment(\.dismiss) private var dismiss
        @Environment(\.openURL) private var openURL
        @Environment(\.scenePhase) private var scenePhase
        @State private var isDenied = false

        private static let guide = URL(
            string: "https://github.com/graveland/rafiki-relay#what-the-relay-sees")!

        var body: some View {
            NavigationStack {
                Form {
                    if isDenied {
                        Section {
                            Text("Notifications for Rafiki are turned off in the Settings app.")
                            Button("Open Settings") {
                                if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                    openURL(url)
                                }
                            }
                        }
                    }
                    ForEach(model.servers.servers) { server in
                        ServerNotificationsSection(model: model, phone: phone, server: server)
                    }
                    Section {
                        Toggle(
                            "Messages from agents",
                            isOn: Binding(
                                get: { phone.takesNotices },
                                set: { takes in
                                    Task {
                                        await phone.setTakesNotices(takes, servers: model.pushServers)
                                    }
                                }))
                        Toggle(
                            "Memory approvals",
                            isOn: Binding(
                                get: { phone.takesProposals },
                                set: { takes in
                                    Task {
                                        await phone.setTakesProposals(takes, servers: model.pushServers)
                                    }
                                }))
                    } footer: {
                        Text(
                            """
                            What an agent tells you without a question, and the changes it wants in your \
                            standing instructions. Questions always come.
                            """)
                    }
                    Section {
                        Toggle(
                            "Number on the app icon",
                            isOn: Binding(
                                get: { phone.showsNumber },
                                set: { shows in
                                    Task { await phone.setShowsNumber(shows, servers: model.pushServers) }
                                }))
                    } footer: {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("How many questions wait for you, on all servers that notify this phone.")
                            Text(
                                """
                                Notifications go through a relay and Apple. Both see that a server sent \
                                something and when, and the number on the icon. They cannot read the text.
                                """)
                            Link("What the relay sees", destination: Self.guide)
                                .font(.footnote)
                        }
                    }
                }
                .navigationTitle("Notifications")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
            .task(id: DeniedCheck(phase: scenePhase, states: phone.states)) {
                isDenied = await PhoneNotifications.shared.isDenied()
            }
        }

        private struct DeniedCheck: Equatable {
            let phase: ScenePhase
            let states: [UUID: PushPhone.State]
        }
    }

    private struct ServerNotificationsSection: View {
        let model: AppModel
        let phone: PushPhone
        let server: ServerProfile
        @State private var isTesting = false
        @State private var testResult: String?

        var body: some View {
            let login = model.pushServer(server.id)
            let state = phone.state(of: server.id)
            Section {
                Toggle(
                    isOn: Binding(
                        get: { state != .off },
                        set: { isOn in
                            guard let login else { return }
                            testResult = nil
                            Task {
                                if isOn { await phone.turnOn(login) } else { await phone.turnOff(login) }
                            }
                        })
                ) {
                    HStack {
                        Text(server.displayName)
                        if state == .working { ProgressView() }
                    }
                }
                .disabled(login == nil || state == .working)
                if case .problem(let reason) = state {
                    Label(reason, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }
                if state == .on, let login {
                    Button("Send a test notification") {
                        isTesting = true
                        testResult = nil
                        Task {
                            testResult = await phone.test(login) ?? "Sent."
                            isTesting = false
                        }
                    }
                    .disabled(isTesting)
                }
            } footer: {
                if let testResult {
                    Text(testResult)
                } else if login == nil {
                    Text("Sign in to this server first.")
                } else if state == .off {
                    Text("Tells you on this phone when an agent has a question for you.")
                }
            }
        }
    }
#endif
