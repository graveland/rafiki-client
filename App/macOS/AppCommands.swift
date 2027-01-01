#if os(macOS)
    import RafikiKit
    import SwiftUI

    /// The menu commands with their shortcuts. The question sheet owns Command with Return and the
    /// arrows, so nothing here uses those. Command with a digit is the sheet's while it is open.
    ///
    /// No item is disabled. SwiftUI can leave a menu item as it was at launch, before a server
    /// is open, and a disabled item swallows its shortcut. Every action checks that it applies.
    struct RafikiCommands: Commands {
        let model: AppModel
        let updater: AppUpdater
        let servers: [ServerProfile]
        @Environment(\.openWindow) private var openWindow

        private func openLibrary(_ section: LibrarySection) {
            model.librarySection = section
            openWindow(id: LibraryView.windowID)
        }

        var body: some Commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Rafiki") {
                    model.mac.revealMainWindow()
                    model.showsAbout = true
                }
                Button("Check for updates") { updater.check() }
                    .disabled(!updater.canCheck)
            }
            CommandGroup(replacing: .newItem) {
                Button("New agent") {
                    model.presentSpawn()
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(before: .toolbar) {
                Button("Agents") {
                    model.sidebar = model.servers.activeID.map(AppModel.SidebarItem.agents)
                }
                .keyboardShortcut("1", modifiers: [.command, .option])
                Button("For you") {
                    model.sidebar = model.servers.activeID.map(AppModel.SidebarItem.forYou)
                }
                .keyboardShortcut("2", modifiers: [.command, .option])
                Button("Search conversations") {
                    openLibrary(.search)
                    model.searchRequests += 1
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                Button("Tasks") {
                    openLibrary(.tasks)
                }
                .keyboardShortcut("3", modifiers: [.command, .option])
                Button("Memory") {
                    openLibrary(.memory)
                }
                .keyboardShortcut("4", modifiers: [.command, .option])
                Button("Memory approvals") {
                    openLibrary(.approvals)
                }
                .keyboardShortcut("5", modifiers: [.command, .option])
                Button("Presets") {
                    openLibrary(.presets)
                }
                .keyboardShortcut("6", modifiers: [.command, .option])
                Button("Secrets") {
                    openLibrary(.secrets)
                }
                .keyboardShortcut("7", modifiers: [.command, .option])
                Divider()
                Button("Expand all agents") { model.setAllExpanded(true) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button("Collapse all agents") { model.setAllExpanded(false) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Toggle(
                    "Hide exited agents",
                    isOn: Binding(get: { model.hidesExited }, set: { model.hidesExited = $0 })
                )
                .keyboardShortcut("e", modifiers: [.command, .shift])
                Divider()
                ForEach(Array(servers.enumerated()), id: \.element.id) {
                    index, server in
                    Button(server.displayName) { model.sidebar = .agents(server.id) }
                        .keyboardShortcut(
                            KeyEquivalent(Character("\(index + 1)")), modifiers: .control)
                }
                Divider()
            }
            CommandMenu("Agent") {
                Button("Write a message") {
                    model.focusMessageBox()
                }
                .keyboardShortcut("l", modifiers: .command)
                Button("Move to the agent list") {
                    model.focusAgentList()
                }
                .keyboardShortcut("r", modifiers: .command)
                Button("Stop turn") {
                    model.stopTurn()
                }
                .keyboardShortcut(".", modifiers: .command)
                Divider()
                Button("Previous agent") { model.moveSelection(by: -1) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Next agent") { model.moveSelection(by: 1) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                Divider()
                Menu("Pinned agents") {
                    ForEach(1...PinnedAgents.shortcutCount, id: \.self) { number in
                        Button("Pinned agent \(number)") { model.openPinned(number) }
                            .keyboardShortcut(
                                KeyEquivalent(Character("\(number)")), modifiers: .command)
                    }
                }
                Button("Pin or unpin agent") { if let selected { model.togglePin(selected) } }
                    .agentShortcut(.pin)
                Button("Edit agent") { if let selected { model.requestEdit(selected) } }
                    .agentShortcut(.edit)
                Button("Resume") {
                    if let selected, AgentRowText.isExited(selected) {
                        Task { await model.resume(selected) }
                    }
                }
                Button("Stop agent") { if let selected { model.requestStop(selected) } }
                    .agentShortcut(.stop)
                Button("Close agent") { if let selected { model.requestClose(selected) } }
                    .agentShortcut(.close)
                Button(selected?.isCloseProtected == true ? "Unprotect from close" : "Protect from close") {
                    if let selected { Task { await model.toggleCloseProtection(selected) } }
                }
                .agentShortcut(.protect)
                Button("Close all exited agents") { model.requestCloseExited() }
                    .agentShortcut(.closeExited)
            }
            CommandMenu("Questions") {
                Button("Next question") {
                    model.showNextQuestion()
                }
                .keyboardShortcut("j", modifiers: .command)
            }
        }

        /// The selected agent, when it accepts actions.
        private var selected: Agent? {
            model.selectedAgent.flatMap { $0.isNative ? nil : $0 }
        }
    }
#endif
