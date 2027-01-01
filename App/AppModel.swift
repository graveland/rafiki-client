import Foundation
import Observation
import RafikiKit
import RafikiSDK

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// A question presented in a sheet. Its identity is the question on the active
/// server, never the session that opened it.
struct ShownQuestion: Identifiable, Equatable {
    let id: String
    /// The agent whose chat opened it, which limits the sheet to that agent's questions.
    var asker: String?
}

/// An open spawn form. Its identity stays while the form lives on the server,
/// so a new session keeps the form and the sheet.
struct OpenSpawn: Identifiable {
    let id = UUID()
    let form: SpawnForm
}

/// Which screen covers the content while the active session cannot be used.
enum SessionGate: Equatable {
    case none
    case signIn
    case versionMismatch(VersionMismatch)
}

/// The alert the shell shows for an error, a close warning or a
/// destructive confirmation.
enum AppDialog {
    case message(title: String, message: String)
    case confirmClear(agent: Agent)
    case confirmStop(agent: Agent, subagentCount: Int)
    case confirmClose(agent: Agent, subagentCount: Int)
    case confirmCloseExited(count: Int, kept: String?)
    case confirmSignOut(server: ServerProfile)
    case confirmRemove(server: ServerProfile)

    var title: String {
        switch self {
        case .message(let title, _):
            return title
        case .confirmStop(let agent, _):
            return AgentActionText.stopTitle(agent)
        case .confirmClear(let agent):
            return AgentActionText.clearTitle(agent)
        case .confirmClose(let agent, _):
            return AgentActionText.closeTitle(agent)
        case .confirmCloseExited(let count, _):
            return AgentActionText.closeExitedTitle(count)
        case .confirmSignOut(let server):
            return ServerActionText.signOutTitle(server)
        case .confirmRemove(let server):
            return ServerActionText.removeTitle(server)
        }
    }

    var message: String {
        switch self {
        case .message(_, let message):
            return message
        case .confirmStop(let agent, let count):
            return AgentActionText.stopMessage(agent, subagentCount: count)
        case .confirmClear:
            return AgentActionText.clearMessage
        case .confirmClose(let agent, let count):
            return AgentActionText.closeMessage(agent, subagentCount: count)
        case .confirmCloseExited(_, let kept):
            return [AgentActionText.closeExitedMessage, kept].compactMap(\.self).joined(separator: "\n")
        case .confirmSignOut(let server):
            return ServerActionText.signOutMessage(server)
        case .confirmRemove(let server):
            return ServerActionText.removeMessage(server)
        }
    }
}

/// The add and edit server form's state. Views bind to the fields; what the
/// form checks and what it refuses lives here and in AppModel.
@MainActor @Observable
final class ServerEditor: Identifiable {
    enum Mode {
        case add
        case edit(ServerProfile, hasToken: Bool)
    }

    let id = UUID()
    let mode: Mode
    var name: String
    var address: String
    var token: String = ""
    private(set) var isSaving = false
    private(set) var problem: String?
    private(set) var canSaveAnyway = false

    init(mode: Mode) {
        self.mode = mode
        switch mode {
        case .add:
            name = ""
            address = ""
        case .edit(let profile, _):
            name = profile.name
            address = profile.url.absoluteString
        }
    }

    var title: String {
        switch mode {
        case .add:
            return "Add server"
        case .edit:
            return "Edit server"
        }
    }

    var hasStoredToken: Bool {
        if case .edit(_, let hasToken) = mode { return hasToken }
        return false
    }

    func clearCheck() {
        problem = nil
        canSaveAnyway = false
    }

    fileprivate func beginSaving() {
        isSaving = true
        problem = nil
        canSaveAnyway = false
    }

    fileprivate func endSaving() {
        isSaving = false
    }

    fileprivate func setProblem(_ message: String?, canSaveAnyway: Bool = false) {
        problem = message
        self.canSaveAnyway = canSaveAnyway
    }
}

/// A server edit waiting for confirmation to move its endpoint.
struct PendingServerMove {
    let editor: ServerEditor
    let server: ServerProfile
    let name: String
    let url: URL
    let newToken: String?
}

/// One app's state: the server list and cache, the active server session, the
/// selected agent, the question on screen, the open spawn form and one
/// composer per opened agent.
@MainActor @Observable
final class AppModel {
    let servers: ServerList
    let cache: DiskCache
    private let otherQuestions = OtherServerQuestions()

    private(set) var session: ServerSession?
    private(set) var activeTokenMissing = false
    private(set) var isOpeningSession = false
    var selectedAgentID: String?
    #if os(iOS)
        /// Rises when a notification opens an agent or a proposal, which can be the one that is open.
        private(set) var placesOpenedFromAlerts = 0
        /// The memory whose proposal a notification opens, until it is on the screen.
        var wantedProposal: String?
    #endif
    var shownQuestion: ShownQuestion?
    private(set) var pendingQuestionReplacement: String?
    private(set) var shownQuestionHasTypedText = false
    private(set) var pendingServerMove: PendingServerMove?
    private(set) var openSpawn: OpenSpawn?
    private(set) var composersByServer: [UUID: [String: Composer]] = [:]
    private(set) var expandedByServer: [UUID: Set<String>] = [:]
    var dialog: AppDialog?
    /// The open edit dialog.
    var agentEdit: AgentEditForm?
    /// The open clone dialog.
    var agentClone: AgentCloneForm?
    let usage = ClaudeUsage()
    let pins: PinnedAgents
    @ObservationIgnored private let lastAgents: LastAgents

    #if os(macOS)
        /// What the first column has selected.
        enum SidebarItem: Hashable {
            case agents(UUID)
            case forYou(UUID)

            var serverID: UUID {
                switch self {
                case .agents(let id), .forYou(let id): return id
                }
            }
        }

        var sidebar: SidebarItem?
        /// Counts the requests for the agent list to take the keyboard.
        private(set) var railFocusRequests = 0
        /// A request no agent list has taken yet, for one that is not on screen.
        @ObservationIgnored private var wantsRailFocus = false
        /// Whether the agent list holds the keyboard, as the list itself reports it.
        @ObservationIgnored var agentListHasKeyboard = false
        /// The same when the main window last lost the keyboard.
        @ObservationIgnored private var agentListHadKeyboard = false
        /// The open agent went away by itself, so the one opened in its place was not chosen.
        @ObservationIgnored private var openAgentWentAway = false
        /// What the library window shows.
        var librarySection = LibrarySection.search
        /// Counts the requests for the search field, to give it the keyboard again.
        var searchRequests = 0
        var showsAbout = false
        let mac: MacExtras
    #endif

    /// Whether the agent list leaves out exited agents.
    var hidesExited: Bool {
        didSet { defaults.set(hidesExited, forKey: Self.hidesExitedKey) }
    }
    private static let hidesExitedKey = "hidesExitedAgents"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var viewServerID: UUID?
    @ObservationIgnored private var pendingAlertQuestionID: String?
    @ObservationIgnored private var pendingAlertServerID: UUID?
    @ObservationIgnored private var alertQuestionWatch = 0
    @ObservationIgnored private var started = false
    @ObservationIgnored private var lifecycleHeld = false
    @ObservationIgnored private var lifecycleQueue: [CheckedContinuation<Void, Never>] = []

    static var allowsLoopbackHTTP: Bool {
        #if os(macOS)
            true
        #elseif targetEnvironment(simulator)
            true
        #else
            false
        #endif
    }

    init(
        defaults: UserDefaults = .standard,
        tokens: (any TokenStore)? = nil,
        cache: DiskCache? = nil
    ) {
        self.defaults = defaults
        self.hidesExited = defaults.bool(forKey: Self.hidesExitedKey)
        self.pins = PinnedAgents(defaults: defaults)
        self.lastAgents = LastAgents(defaults: defaults)
        self.servers = ServerList(defaults: defaults, tokens: tokens ?? KeychainTokenStore())
        if let cache {
            self.cache = cache
        } else {
            let root =
                (try? DiskCache.defaultRoot())
                ?? URL.cachesDirectory.appending(
                    path: "dev.graveland.rafiki", directoryHint: .isDirectory)
            self.cache = DiskCache(root: root)
        }
        #if os(macOS)
            let extras = MacExtras(defaults: defaults)
            self.mac = extras
            extras.connect(self)
            AppDelegate.reopen = { [weak self] in self?.revealMainWindow() }
        #else
            PhoneNotifications.shared.connect(self)
        #endif
    }

    // MARK: - macOS extras

    #if os(macOS)
        var quickPrompt: QuickPrompt { mac.quickPrompt }
        var alerts: AlertSettings { mac.alerts }
        var hotkeyCenter: HotkeyCenter { mac.hotkeyCenter }

        func attachMainWindow(_ window: NSWindow?) {
            mac.setMainWindow(window)
        }

        func installWindowOpeners(
            main: @escaping @MainActor () -> Void, library: @escaping @MainActor () -> Void
        ) {
            mac.installWindowOpeners(main: main, library: library)
        }

        func revealMainWindow() {
            mac.revealMainWindow()
        }

        /// Whether a question or a form is in front of the conversation, which owns the keyboard
        /// while it is up.
        private var sheetIsUp: Bool {
            shownQuestion != nil || openSpawn != nil || agentEdit != nil || agentClone != nil
        }

        /// Gives the keyboard to the open agent's message box, unless a sheet is in front of it.
        func focusMessageBox() {
            guard !sheetIsUp, gate == .none else { return }
            selectedAgentID.flatMap(composer(for:))?.requestFocus()
        }

        /// The question a stop or a close asks, waiting for its answer key. While it is up every
        /// key belongs to it.
        private(set) var endPrompt: EndPrompt?

        /// Asks before ending `agent`, the way the cockpit's `x` does: the outcome follows the
        /// row's state, one letter per answer, and any other key cancels. The main window shows the
        /// question and takes its answer, so it comes forward, and nothing is asked while a sheet
        /// or the sign-in covers it.
        private func askToEnd(_ agent: Agent, verb: EndPrompt.Verb) {
            guard !sheetIsUp, gate == .none, !mac.mainWindowHasSheet else { return }
            if !mac.mainWindowHasKeyboard { mac.revealMainWindow() }
            let below = session?.agents.tree.subagents(of: agent.id) ?? []
            endPrompt = EndPrompt(
                agentID: agent.id, name: agent.title, verb: verb,
                liveSubagents: below.filter { $0.display != .exited }.count,
                exitedSubagents: below.filter { $0.display == .exited }.count)
        }

        /// Answers the open question with a key press. Returns whether the key was the question's.
        func answerEndPrompt(_ press: EndPrompt.Press) -> Bool {
            guard let prompt = endPrompt else { return false }
            switch prompt.reply(to: press) {
            case .wait:
                return true
            case .cancel:
                endPrompt = nil
                return true
            case .cancelAndPass:
                endPrompt = nil
                return false
            case .run(let action):
                endPrompt = nil
                Task { await performEnd(prompt.agentID, action: action) }
                return true
            }
        }

        /// Answers the open question with a click on one of its answers.
        func answerEndPrompt(_ option: EndPrompt.Option) {
            guard let prompt = endPrompt else { return }
            endPrompt = nil
            guard let action = prompt.action(for: option.key) else { return }
            Task { await performEnd(prompt.agentID, action: action) }
        }

        func cancelEndPrompt() {
            endPrompt = nil
        }

        /// Takes the question back when its window loses the keyboard, so that it cannot take a
        /// key typed there later.
        func windowLostKeyboard(_ window: NSWindow?) {
            guard mac.isMainWindow(window) else { return }
            if endPrompt != nil { endPrompt = nil }
            agentListHadKeyboard = agentListHasKeyboard
        }

        /// Gives the keyboard back to the pane that had it, because SwiftUI lets go of it when
        /// another window of the app takes over. A click that brought the window forward has
        /// chosen by the time this looks, and keeps its choice.
        func windowGotKeyboard(_ window: NSWindow?) {
            guard mac.isMainWindow(window) else { return }
            let toAgentList = agentListHadKeyboard
            Task { @MainActor [weak self] in
                guard let self, mac.mainWindowIsBare, !mac.mainWindowHasSheet else { return }
                if toAgentList { focusAgentList() } else { focusMessageBox() }
            }
        }

        /// Ends the agent the way the answer asked.
        func performEnd(_ id: String, action: EndPrompt.Action) async {
            guard let session, let agent = session.agents.tree.agent(id), !agent.isNative else {
                return
            }
            do {
                switch action.verb {
                case .stop:
                    try await session.actions.kill(id, scope: action.scope)
                case .close:
                    let warning = try await session.actions.close(id, scope: action.scope)
                    if let warning {
                        showMessage(title: "Close \(agent.title)", message: warning)
                    }
                }
            } catch {
                showMessage(
                    title: "Could not \(action.verb.word) \(agent.title)",
                    message: message(for: error))
            }
            pruneSelection()
        }

        /// Runs one of the agent list's bare letters.
        private func perform(_ verb: PaneKey.RailVerb) {
            switch verb {
            case .newAgent:
                presentSpawn()
            case .endAgent:
                endSelected()
            case .closeExited:
                requestCloseExited()
            case .resume:
                guard let agent = selectedAgent, AgentRowText.isExited(agent) else { return }
                Task { await resume(agent) }
            case .edit:
                if let agent = selectedAgent { requestEdit(agent) }
            case .toggleProtection:
                if let agent = selectedAgent { Task { await toggleCloseProtection(agent) } }
            case .secrets:
                mac.openLibrary(.secrets)
            case .presets:
                mac.openLibrary(.presets)
            }
        }

        /// Gives the keyboard to the agent list, where the arrow keys move through the rows and
        /// expand or collapse them.
        func focusAgentList() {
            guard !sheetIsUp, gate == .none else { return }
            if let session { sidebar = .agents(session.server.id) }
            wantsRailFocus = true
            railFocusRequests += 1
        }

        /// Whether the manager of the agent list must give it the keyboard. Each request is
        /// answered once.
        func takeRailFocusRequest() -> Bool {
            defer { wantsRailFocus = false }
            return wantsRailFocus
        }

        /// Whether the keystroke being handled is the agent list's own movement: Up and Down,
        /// which move through the rows and switch agent with Option-Command, and Left, which folds a row
        /// or opens its parent. The keyboard stays in the list then; every other selection, a
        /// click, a new agent, a form that made it, Command with a digit or a server that opened
        /// one, goes to the message box. An arrow key carries the number pad and function flags,
        /// which no one holds, so only the four modifiers count.
        private var selectionIsFromTheAgentListKeys: Bool {
            guard let event = NSApp.currentEvent, event.type == .keyDown,
                agentListHasKeyboard
            else { return false }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
            switch event.specialKey {
            case .upArrow, .downArrow: return modifiers.isEmpty || modifiers == [.command, .option]
            case .leftArrow: return modifiers.isEmpty || modifiers == .command
            default: return false
            }
        }

        /// Does what a pane key asks, as `PaneKey.action` decided it.
        func performPaneAction(_ action: PaneKey.Action) {
            switch action {
            case .focus(.messageBox): focusMessageBox()
            case .focus(.agentList): focusAgentList()
            case .railVerb(let verb): perform(verb)
            }
        }

        /// Opens the pinned agent with this number, ready to type.
        func openPinned(_ number: Int) {
            guard shownQuestion == nil, openSpawn == nil, agentEdit == nil,
                agentClone == nil, dialog == nil,
                let session
            else { return }
            let pinned = pins.shown(server: session.server.id, in: session.agents.tree)
            guard pinned.indices.contains(number - 1) else { return }
            sidebar = .agents(session.server.id)
            selectAgent(pinned[number - 1])
        }

        func openQuickPrompt() {
            mac.showQuickPrompt()
        }

        func hideQuestionPopup() {
            mac.hideQuestionPopup()
        }

        func sendQuickPrompt() async {
            if await quickPrompt.submit() {
                mac.hideQuickPrompt()
            }
        }

        func newAgentFromQuickPrompt() {
            guard canSpawn else { return }
            let text = quickPrompt.text
            guard presentSpawn(prompt: text) else { return }
            quickPrompt.text = ""
            mac.hideQuickPrompt()
        }

        func openAgentFromQuestionPopup(_ agentID: String) {
            mac.requestOpenAgentFromQuestionPopup(agentID)
        }

        var canShowNextQuestion: Bool {
            QuestionMenu.next(after: shownQuestionID, in: session?.questions.questions ?? []) != nil
        }

        var canStopTurn: Bool {
            guard let session, session.problem == nil, session.isOnline else { return false }
            guard let id = selectedAgentID, let agent = session.agents.tree.agent(id)
            else { return false }
            guard !agent.isNative, !AgentRowText.isExited(agent), AgentRowText.isWorking(agent)
            else { return false }
            return composer(for: id) != nil
        }

        func stopTurn() {
            guard canStopTurn, let id = selectedAgentID, let composer = composer(for: id)
            else { return }
            Task { await composer.stop() }
        }
    #endif

    // MARK: - Alerts

    /// Opens the question of a clicked notification. False when it no longer waits.
    @discardableResult
    func openQuestionFromAlert(_ id: String) -> Bool {
        clearPendingAlertQuestion()
        #if os(macOS)
            revealMainWindow()
        #endif
        let questions = session?.questions.questions ?? []
        switch QuestionAlerts.openResult(for: id, in: questions) {
        case .open(let questionID):
            requestShowQuestion(questionID)
            return true
        case .gone:
            if servers.active != nil, session?.questions.state != .live {
                deferAlertQuestion(id)
                return true
            }
            showMessage(title: "Question", message: QuestionAlerts.goneMessage)
            return false
        }
    }

    /// Keeps a clicked question id until the session's store is live.
    private func deferAlertQuestion(_ id: String) {
        pendingAlertQuestionID = id
        pendingAlertServerID = servers.activeID
        rearmAlertQuestionWatch()
    }

    private func rearmAlertQuestionWatch() {
        alertQuestionWatch += 1
        let watch = alertQuestionWatch
        withObservationTracking {
            _ = session?.questions.state
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.alertQuestionWatch == watch,
                    let pending = self.pendingAlertQuestionID
                else { return }
                self.considerPendingAlertQuestion(pending)
            }
        }
    }

    private func considerPendingAlertQuestion(_ id: String) {
        guard let serverID = pendingAlertServerID, servers.activeID == serverID else {
            clearPendingAlertQuestion()
            return
        }
        guard let session, session.server.id == serverID,
            session.questions.state == .live
        else {
            rearmAlertQuestionWatch()
            return
        }
        pendingAlertQuestionID = nil
        pendingAlertServerID = nil
        let opened = openQuestionFromAlert(id)
        #if os(macOS)
            if !opened { mac.discardQuestionAlert(id) }
        #else
            _ = opened
        #endif
    }

    #if os(iOS)
        /// Opens a question of any saved server.
        func openQuestion(_ id: String, on server: UUID) async {
            guard servers.servers.contains(where: { $0.id == server }) else { return }
            start()
            await switchServer(to: server)
            leaveForms()
            openQuestionFromAlert(id)
        }

        /// Closes the forms that would cover what a notification opens. One that holds input stays,
        /// and what was opened shows once the person is done with it.
        private func leaveForms() {
            if let form = openSpawn?.form, !form.blocksDismissal { cancelSpawn() }
            if let form = agentEdit, !form.blocksDismissal { finishEdit() }
            if let form = agentClone, !form.isWorking { finishClone() }
        }

        /// Opens an agent of any saved server. A sheet with something typed in it stays above it.
        func openAgent(_ id: String, on server: UUID) async {
            guard servers.servers.contains(where: { $0.id == server }) else { return }
            start()
            await switchServer(to: server)
            leaveForms()
            if !shownQuestionHasTypedText { closeQuestion() }
            wantedProposal = nil
            selectAgent(id)
            placesOpenedFromAlerts += 1
        }

        /// Opens the proposed change of a memory on any saved server, as `openAgent` does.
        func openProposal(_ id: String, on server: UUID) async {
            guard servers.servers.contains(where: { $0.id == server }) else { return }
            start()
            await switchServer(to: server)
            leaveForms()
            if !shownQuestionHasTypedText { closeQuestion() }
            wantedProposal = id
            selectAgent(nil)
            placesOpenedFromAlerts += 1
        }

        /// The notices that are open on the open server, or nil when that is not known.
        var openNotices: (server: UUID, ids: Set<String>)? {
            guard let session, session.notices.isLive else { return nil }
            return (session.server.id, Set(session.notices.open.map(\.id)))
        }

        /// The proposals that wait on the open server, or nil when not all of them are known.
        var waitingProposals: (server: UUID, ids: Set<String>, readAt: Date)? {
            guard let session, let readAt = session.memory.readAt, !session.memory.hasMore else {
                return nil
            }
            return (session.server.id, Set(session.memory.items.map(\.id)), readAt)
        }

        /// The number that a server has for this phone, or nil when that is not known: it counts
        /// proposals and results when the phone is told of them, and of the servers that are not open
        /// only the questions are known here.
        func phoneNumber(on id: UUID, _ phone: PushPhone) -> Int? {
            let others = phone.takes(.memory) || phone.takes(.result)
            guard let session, session.server.id == id else {
                return others ? nil : otherQuestions.waiting(on: id)?.count
            }
            guard var count = session.questions.waitingIDs?.count else { return nil }
            if phone.takes(.memory) {
                guard session.memory.isLoaded, !session.memory.hasMore else { return nil }
                count += session.memory.items.count
            }
            if phone.takes(.result) {
                guard session.notices.isLive else { return nil }
                count += session.notices.results.count
            }
            return count
        }

        /// The questions that await an answer on a server, or nil when that is not known.
        func waitingQuestions(on id: UUID) -> Set<String>? {
            if let session, session.server.id == id { return session.questions.waitingIDs }
            return otherQuestions.waiting(on: id)
        }

        /// A server with this phone's login there. Nil when it is signed out.
        func pushServer(_ id: UUID) -> PushPhone.Server? {
            guard let profile = servers.servers.first(where: { $0.id == id }),
                let token = (try? servers.token(for: id)) ?? nil
            else { return nil }
            return .init(profile: profile, token: token)
        }

        var pushServers: [PushPhone.Server] { servers.servers.compactMap { pushServer($0.id) } }
    #endif

    /// Repairs the notifications of this phone. `force` checks even what was checked just now.
    func refreshPush(force: Bool = false) {
        #if os(iOS)
            guard let phone = PhoneNotifications.shared.phone else { return }
            Task { await phone.refresh(pushServers, force: force) }
        #endif
    }

    /// Ends the notifications of a server. Made while the server still has its login, and called
    /// once that is gone.
    private func pushDeparture(_ id: UUID) -> @MainActor () -> Void {
        #if os(iOS)
            guard let phone = PhoneNotifications.shared.phone else { return {} }
            let login = pushServer(id)
            return { Task { await phone.forget(id, login: login) } }
        #else
            return {}
        #endif
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        isOpeningSession = servers.active != nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.withLifecycle {
                self.generation += 1
                let gen = self.generation
                await self.syncLocked(generation: gen)
            }
        }
    }

    func suspendActive() {
        session?.suspend()
        otherQuestions.pause()
    }

    func resumeActive() {
        session?.resume()
        otherQuestions.resume()
        seeOpenAgent()
    }

    func activate(_ id: UUID) {
        Task { @MainActor [weak self] in await self?.switchServer(to: id) }
    }

    private func switchServer(to id: UUID) async {
        await withLifecycle {
            guard self.servers.servers.contains(where: { $0.id == id }),
                self.servers.activeID != id
            else { return }
            self.servers.activate(id)
            self.noteActiveServer()
            self.generation += 1
            let gen = self.generation
            await self.syncLocked(generation: gen)
        }
    }

    /// What decides whether the open agent still exists.
    struct OpenAgent: Equatable {
        let id: String?
        let isListed, isCurrent: Bool
    }

    var openAgent: OpenAgent {
        OpenAgent(
            id: selectedAgentID, isListed: selectedAgent != nil,
            isCurrent: session?.agents.state == .live)
    }

    /// Leaves an agent that was closed while the app was away. The server refuses its conversation.
    func leaveGoneAgent() {
        guard let session, session.server.id == servers.activeID else { return }
        if lastAgents.isGone(
            selectedAgentID, from: session.agents.tree, isCurrent: session.agents.state == .live)
        {
            dropGoneAgent()
        }
    }

    private func dropGoneAgent() {
        setSelectedAgent(nil)
        #if os(macOS)
            openAgentWentAway = true
        #endif
    }

    #if os(macOS)
        /// The agent to open while none is: the last one of this server, else the first pinned one,
        /// else the first of the list.
        var agentToOpen: String? {
            guard selectedAgentID == nil, let session, session.server.id == servers.activeID else {
                return nil
            }
            let (pinned, rest) = agentRows(session)
            return lastAgents.choice(
                server: session.server.id, in: session.agents.tree,
                isCurrent: session.agents.state == .live, rows: pinned + rest)
        }

        /// Opens `agentToOpen`. In the place of an agent that went away it leaves the keyboard
        /// alone: what the person is typing was not meant for this one.
        func openAgentToOpen(_ id: String) {
            selectAgent(id, focusesMessageBox: !openAgentWentAway)
        }
    #endif

    // MARK: - Reading state

    var needsSignIn: Bool {
        guard servers.active != nil else { return false }
        if let session { return session.problem == .signInNeeded }
        return activeTokenMissing
    }

    var gate: SessionGate {
        if let session, case .versionMismatch(let mismatch) = session.problem {
            return .versionMismatch(mismatch)
        }
        if needsSignIn { return .signIn }
        return .none
    }

    var openQuestionCount: Int {
        session?.questions.openCount ?? 0
    }

    /// How much waits for the person on the open server: the length of `ForYouView` without the
    /// questions that wait for the agent.
    var forYouCount: Int {
        guard let session else { return 0 }
        return openQuestionCount + session.memory.items.count + session.notices.results.count
            + session.phones.phones.count
    }

    /// The same for any server, or nil when that is not known. Of the servers that are not open only
    /// the questions are.
    func forYouCount(for serverID: UUID) -> Int? {
        if let session, session.server.id == serverID { return forYouCount }
        return otherQuestions.count(for: serverID)
    }

    /// The questions that await an answer on the servers that are not open.
    var otherServersQuestionCount: Int {
        servers.servers.filter { $0.id != servers.activeID }
            .reduce(0) { $0 + (forYouCount(for: $1.id) ?? 0) }
    }

    func showNextQuestion() {
        guard
            let next = QuestionMenu.next(
                after: shownQuestionID, in: session?.questions.questions ?? []),
            let id = QuestionAlerts.normalizedID(next.id)
        else { return }
        requestShowQuestion(id)
    }

    var shownQuestionID: String? {
        get { shownQuestion?.id }
        set {
            if let newValue {
                requestShowQuestion(newValue)
            } else {
                clearShownQuestion()
            }
        }
    }

    var spawnForm: SpawnForm? {
        openSpawn?.form
    }

    var canSpawn: Bool {
        guard let session else { return false }
        return session.problem == nil
    }

    func composer(for childID: String) -> Composer? {
        guard let serverID = servers.activeID else { return nil }
        return composersByServer[serverID]?[childID]
    }

    /// The agents whose subagents are shown. Everything starts collapsed.
    func expandedAgents(for serverID: UUID) -> Set<String> {
        expandedByServer[serverID] ?? []
    }

    func hasStoredToken(for id: UUID) -> Bool {
        ((try? servers.token(for: id)) ?? nil) != nil
    }

    func makeEditor(for profile: ServerProfile?) -> ServerEditor {
        guard let profile else { return ServerEditor(mode: .add) }
        return ServerEditor(mode: .edit(profile, hasToken: hasStoredToken(for: profile.id)))
    }

    // MARK: - Selection and sheets

    func selectAgent(_ id: String?) {
        selectAgent(id, focusesMessageBox: true)
    }

    private func selectAgent(_ id: String?, focusesMessageBox: Bool) {
        if let id, let session {
            for parent in session.agents.tree.ancestors(of: id) {
                setExpanded(true, serverID: session.server.id, agentID: parent)
            }
        }
        setSelectedAgent(id)
        ensureComposer(for: id)
        #if os(macOS)
            endPrompt = nil
            openAgentWentAway = false
            if focusesMessageBox, !selectionIsFromTheAgentListKeys { focusMessageBox() }
        #endif
    }

    private func setSelectedAgent(_ id: String?) {
        let previous = selectedAgentID
        selectedAgentID = id
        if let id, let server = servers.activeID { lastAgents.remember(id, server: server) }
        if let previous, previous != id {
            session?.closeTranscript(previous)
        }
        #if os(macOS)
            mac.agentSelected(id)
        #endif
        seeOpenAgent()
    }

    /// Whether the person has the conversation of this agent before them.
    func isOnScreen(agent id: String) -> Bool {
        guard selectedAgentID == id, shownQuestion == nil else { return false }
        #if os(macOS)
            return mac.showsMainWindow
        #else
            return UIApplication.shared.applicationState == .active
        #endif
    }

    /// The conversation says what the notices of its agent say, so they need not wait any more.
    func seeOpenAgent() {
        guard let id = selectedAgentID, isOnScreen(agent: id) else { return }
        session?.notices.see(agent: id)
    }

    func showQuestion(_ id: String, asker: String? = nil) {
        requestShowQuestion(id, asker: asker)
    }

    /// Shows a question, asking first when the open sheet holds typed text and
    /// another question would replace it.
    func requestShowQuestion(_ id: String, asker: String? = nil) {
        guard let clean = QuestionAlerts.normalizedID(id) else { return }
        guard shownQuestionID != clean else { return }
        if shownQuestion != nil, shownQuestionHasTypedText {
            pendingQuestionReplacement = clean
            return
        }
        showQuestionNow(clean, asker: asker)
    }

    func confirmQuestionReplacement(_ id: String) {
        pendingQuestionReplacement = nil
        showQuestionNow(id)
    }

    func cancelQuestionReplacement() {
        pendingQuestionReplacement = nil
    }

    func setShownQuestionTypedText(_ hasTypedText: Bool) {
        shownQuestionHasTypedText = hasTypedText
    }

    private func showQuestionNow(_ id: String, asker: String? = nil) {
        pendingQuestionReplacement = nil
        shownQuestionHasTypedText = false
        shownQuestion = ShownQuestion(id: id, asker: asker)
    }

    func closeQuestion() {
        clearShownQuestion()
    }

    private func clearShownQuestion() {
        shownQuestion = nil
        pendingQuestionReplacement = nil
        shownQuestionHasTypedText = false
    }

    /// Opens the spawn form or reuses the open one. Returns false when an open
    /// form with its own prompt or a spawned form keeps the prompt.
    @discardableResult
    func presentSpawn(prompt: String = "") -> Bool {
        guard let session, session.problem == nil else { return false }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let accepted: Bool
        if let openSpawn {
            if QuickPrompt.canSetSpawnPrompt(
                formPrompt: openSpawn.form.prompt, spawned: openSpawn.form.spawned != nil)
            {
                if !trimmed.isEmpty { openSpawn.form.prompt = prompt }
                accepted = true
            } else {
                accepted = false
            }
        } else {
            let form = SpawnForm(
                client: session.client, defaults: defaults, server: session.server.id)
            form.prompt = prompt
            openSpawn = OpenSpawn(form: form)
            accepted = true
        }
        #if os(macOS)
            mac.revealMainWindow()
        #endif
        return accepted
    }

    /// Opens the spawn form for an agent that continues a conversation.
    func presentFork(_ fork: ForkSource) {
        guard let session, session.problem == nil else {
            return showMessage(title: "Could not fork", message: "The server is not available.")
        }
        if let openSpawn, openSpawn.form.hasUnsentPrompt || openSpawn.form.isSpawning {
            showMessage(
                title: "Could not fork", message: "Finish or cancel the open form for a new agent first.")
        } else {
            openSpawn = OpenSpawn(
                form: SpawnForm(
                    client: session.client, defaults: defaults, server: session.server.id, fork: fork,
                    source: session.agents.tree.agent(fork.childID)))
        }
        #if os(macOS)
            mac.revealMainWindow()
        #endif
    }

    func presetForm(
        _ row: Rafiki_V1_PresetRow, isNew: Bool, known: [Rafiki_V1_PresetRow], client: RafikiClient
    ) -> PresetForm {
        PresetForm(
            row, isNew: isNew, known: known, client: client, defaults: defaults,
            server: session?.server.id ?? UUID())
    }

    func cancelSpawn() {
        openSpawn = nil
    }

    func finishSpawn(_ childID: String) {
        openSpawn = nil
        selectAgent(childID)
        if let session {
            Task { await session.agents.refresh() }
        }
    }

    func setExpanded(_ expanded: Bool, serverID: UUID, agentID: String) {
        if expanded {
            expandedByServer[serverID, default: []].insert(agentID)
        } else {
            expandedByServer[serverID]?.remove(agentID)
        }
    }

    /// Expands or collapses every agent of the active server.
    func setAllExpanded(_ expanded: Bool) {
        guard let session else { return }
        expandedByServer[session.server.id] =
            expanded
            ? Set(session.agents.tree.rows(expanded: nil).filter { $0.childCount > 0 }.map(\.id)) : []
    }

    /// The rows of the agent list: the pinned agents, then the others.
    func agentRows(_ session: ServerSession) -> (pinned: [AgentRow], rest: [AgentRow]) {
        let tree = session.agents.tree
        return tree.rows(
            expanded: expandedAgents(for: session.server.id),
            pinned: pins.shown(server: session.server.id, in: tree),
            hidingExited: hidesExited, selected: selectedAgentID)
    }

    func isPinned(_ agent: Agent) -> Bool {
        session.map { pins.isPinned(agent.id, server: $0.server.id) } ?? false
    }

    func togglePin(_ agent: Agent) {
        guard let session else { return }
        pins.toggle(agent.id, server: session.server.id)
    }

    /// Selects the agent `offset` rows away from the selected one.
    func moveSelection(by offset: Int) {
        guard let session else { return }
        let (pinned, rest) = agentRows(session)
        let rows = pinned + rest
        guard !rows.isEmpty else { return }
        guard let current = rows.firstIndex(where: { $0.id == selectedAgentID }) else {
            selectAgent(offset > 0 ? rows.first?.id : rows.last?.id)
            return
        }
        let target = min(max(current + offset, 0), rows.count - 1)
        if target != current { selectAgent(rows[target].id) }
    }

    var selectedAgent: Agent? {
        guard let selectedAgentID else { return nil }
        return session?.agents.tree.agent(selectedAgentID)
    }

    // MARK: - Servers

    func save(_ editor: ServerEditor) async -> Bool {
        await saveServer(editor, force: false)
    }

    func saveAnyway(_ editor: ServerEditor) async -> Bool {
        await saveServer(editor, force: true)
    }

    private func saveServer(_ editor: ServerEditor, force: Bool) async -> Bool {
        guard !editor.isSaving else { return false }
        editor.beginSaving()
        defer { editor.endSaving() }
        let name = editor.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            editor.setProblem("Enter a name for this server.")
            return false
        }
        let url: URL
        do {
            url = try ServerAddress.parse(
                editor.address, allowsLoopbackHTTP: Self.allowsLoopbackHTTP)
        } catch {
            editor.setProblem(message(for: error))
            return false
        }
        let typedToken = editor.token.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing: ServerProfile?
        if case .edit(let profile, _) = editor.mode {
            existing = profile
        } else {
            existing = nil
        }
        let endpointMoved = existing.map { ServerEndpoint.moved(from: $0.url, to: url) } ?? false
        let storedToken: String?
        if let existing {
            storedToken = (try? servers.token(for: existing.id)) ?? nil
        } else {
            storedToken = nil
        }
        if case .add = editor.mode, typedToken.isEmpty {
            editor.setProblem("Enter a token.")
            return false
        }
        let checkToken = ServerCheck.tokenToCheck(
            typed: typedToken, stored: storedToken, endpointMoved: endpointMoved)
        if !force, let token = checkToken {
            let outcome = await ServerCheck.run(address: url, token: token)
            if outcome != .ok {
                editor.setProblem(outcome.message, canSaveAnyway: outcome.canSaveAnyway)
                return false
            }
        }
        switch editor.mode {
        case .add:
            return await withLifecycle {
                do {
                    _ = try self.servers.add(name: name, url: url, token: typedToken)
                    self.noteActiveServer()
                    self.generation += 1
                    let gen = self.generation
                    await self.syncLocked(generation: gen)
                    return true
                } catch {
                    editor.setProblem(self.message(for: error))
                    return false
                }
            }
        case .edit(let profile, _):
            let newToken: String? = typedToken.isEmpty ? nil : typedToken
            if endpointMoved {
                pendingServerMove = PendingServerMove(
                    editor: editor, server: profile, name: name, url: url, newToken: newToken)
                return false
            }
            return await performServerUpdate(
                editor, id: profile.id, name: name, url: url, newToken: newToken)
        }
    }

    /// Carries out the confirmed move.
    func confirmServerMove(_ move: PendingServerMove) async -> Bool {
        if pendingServerMove?.editor === move.editor {
            pendingServerMove = nil
        }
        return await performServerUpdate(
            move.editor, id: move.server.id, name: move.name, url: move.url,
            newToken: move.newToken)
    }

    func cancelServerMove() {
        pendingServerMove = nil
    }

    private func performServerUpdate(
        _ editor: ServerEditor, id: UUID, name: String, url: URL, newToken: String?
    ) async -> Bool {
        await withLifecycle {
            do {
                try await self.updateServerLocked(id, name: name, url: url, newToken: newToken)
                return true
            } catch {
                editor.setProblem(self.message(for: error))
                return false
            }
        }
    }

    func signIn(serverID: UUID, token: String) async -> String? {
        guard let profile = servers.servers.first(where: { $0.id == serverID }) else {
            return "This server is no longer saved."
        }
        let outcome = await ServerCheck.run(address: profile.url, token: token)
        if outcome != .ok {
            return outcome.message
        }
        return await withLifecycle {
            guard self.servers.servers.contains(where: { $0.id == serverID }) else {
                return "This server is no longer saved."
            }
            do {
                try self.servers.setToken(token, for: serverID)
            } catch {
                return self.message(for: error)
            }
            self.refreshPush(force: true)
            if self.servers.activeID == serverID {
                self.generation += 1
                let gen = self.generation
                await self.syncLocked(generation: gen)
            }
            return nil
        }
    }

    @discardableResult
    func signOut(_ id: UUID) async -> String? {
        await withLifecycle {
            let leavePush = self.pushDeparture(id)
            do {
                try await ServerDeparture.perform(
                    { try self.servers.signOut(id) },
                    then: {
                        leavePush()
                        if self.pendingAlertServerID == id {
                            self.clearPendingAlertQuestion()
                        }
                        if self.session?.server.id == id {
                            await self.closeSessionLocked()
                        }
                        await self.cache.wipe(server: id)
                        self.forgetServerContent(id)
                        let active = self.servers.activeID == id
                        if active {
                            self.setSelectedAgent(nil)
                            self.clearShownQuestion()
                            self.openSpawn = nil
                            self.agentEdit = nil
                            self.agentClone = nil
                        }
                        if active {
                            self.generation += 1
                            let gen = self.generation
                            await self.syncLocked(generation: gen)
                        }
                    })
            } catch {
                return self.message(for: error)
            }
            return nil
        }
    }

    @discardableResult
    func remove(_ id: UUID) async -> String? {
        await withLifecycle {
            let wasActive = self.servers.activeID == id
            let leavePush = self.pushDeparture(id)
            do {
                try await ServerDeparture.perform(
                    {
                        try self.servers.remove(id)
                        self.pins.forget(server: id)
                        self.lastAgents.forget(server: id)
                    },
                    then: {
                        leavePush()
                        if self.pendingAlertServerID == id {
                            self.clearPendingAlertQuestion()
                        }
                        if self.session?.server.id == id {
                            await self.closeSessionLocked()
                        }
                        await self.cache.wipe(server: id)
                        self.forgetServerContent(id)
                        if wasActive {
                            self.generation += 1
                            let gen = self.generation
                            await self.syncLocked(generation: gen)
                        }
                    })
            } catch {
                return self.message(for: error)
            }
            return nil
        }
    }

    private func forgetServerContent(_ id: UUID) {
        composersByServer[id] = nil
        expandedByServer[id] = nil
    }

    private func updateServerLocked(
        _ id: UUID, name: String, url: URL, newToken: String?
    ) async throws {
        guard let profile = servers.servers.first(where: { $0.id == id }) else {
            throw ServerListError.unknownServer
        }
        let moved = ServerEndpoint.moved(from: profile.url, to: url)
        let urlChanged = profile.url.absoluteString != url.absoluteString
        let wasActive = servers.activeID == id
        let leavePush = pushDeparture(id)
        if moved {
            if wasActive {
                await closeSessionLocked()
            }
            await cache.wipe(server: id)
            forgetServerContent(id)
            if wasActive {
                setSelectedAgent(nil)
                clearShownQuestion()
                openSpawn = nil
                agentEdit = nil
                agentClone = nil
            }
        }
        do {
            try servers.update(id, name: name, url: url)
            if moved { leavePush() }
            if let newToken {
                try servers.setToken(newToken, for: id)
            }
        } catch {
            if wasActive, moved || urlChanged || newToken != nil {
                generation += 1
                let gen = generation
                await syncLocked(generation: gen)
            }
            throw error
        }
        refreshPush(force: true)
        guard wasActive else { return }
        if moved || urlChanged || newToken != nil {
            generation += 1
            let gen = generation
            await syncLocked(generation: gen)
        }
    }

    // MARK: - Agent actions

    /// Whether an agent has exited, so a change to it needs no restart notice.
    func isExited(_ id: String) -> Bool {
        guard let agent = session?.agents.tree.agent(id) else { return false }
        return AgentRowText.isExited(agent)
    }

    /// An edit form for a claude agent, for the checklist the context view opens.
    func claudeToolsForm(for agent: Agent) -> AgentEditForm? {
        guard !agent.isNative, agent.kind == "claude", let session else { return nil }
        return AgentEditForm(agent: agent, client: session.client, defaults: defaults)
    }

    func requestEdit(_ agent: Agent) {
        guard !agent.isNative, let session else { return }
        agentEdit = AgentEditForm(
            agent: agent, client: session.client, defaults: defaults)
    }

    /// Closes the edit dialog. Some of a failed save may have been taken, so the list is read
    /// again either way.
    func finishEdit() {
        guard let form = agentEdit else { return }
        agentEdit = nil
        guard let session else { return }
        if let id = form.replacement {
            pins.replace(form.id, with: id, server: session.server.id)
            let draft = composer(for: form.id)?.text ?? ""
            if selectedAgentID == form.id {
                selectAgent(id)
                if !draft.isEmpty { composer(for: id)?.text = draft }
            }
        }
        Task { await session.agents.refresh() }
        if !form.notices.isEmpty {
            showMessage(title: form.title, message: form.notices.joined(separator: "\n"))
        }
    }

    func requestClone(_ agent: Agent) {
        guard !agent.isNative, let session else { return }
        agentClone = AgentCloneForm(agent: agent, client: session.client, defaults: defaults)
    }

    func finishClone() {
        guard let form = agentClone else { return }
        agentClone = nil
        guard let session, let id = form.cloneID else { return }
        selectAgent(id)
        Task { await session.agents.refresh() }
        if !form.notices.isEmpty {
            showMessage(title: form.title, message: form.notices.joined(separator: "\n"))
        }
    }

    func requestClear(_ agent: Agent) {
        guard !agent.isNative, agent.display != .exited else { return }
        dialog = .confirmClear(agent: agent)
    }

    func clear(_ agent: Agent) async {
        await command("/clear", to: agent, failure: "Could not clear \(agent.title)")
    }

    func compact(_ agent: Agent) async {
        await command("/compact", to: agent, failure: "Could not compact \(agent.title)")
    }

    private func command(_ text: String, to agent: Agent, failure: String) async {
        guard let session, !agent.isNative else { return }
        do {
            try await session.actions.command(agent.id, text)
        } catch {
            showMessage(title: failure, message: message(for: error))
        }
    }

    func requestStop(_ agent: Agent) {
        guard !agent.isNative, agent.display != .exited else { return }
        #if os(macOS)
            askToEnd(agent, verb: .stop)
        #else
            dialog = .confirmStop(agent: agent, subagentCount: subagentCount(for: agent))
        #endif
    }

    func requestClose(_ agent: Agent) {
        guard !agent.isNative, !refusesClose(agent) else { return }
        #if os(macOS)
            askToEnd(agent, verb: .close)
        #else
            dialog = .confirmClose(agent: agent, subagentCount: subagentCount(for: agent))
        #endif
    }

    /// Says why a protected agent is not closed. Returns whether it is one.
    private func refusesClose(_ agent: Agent) -> Bool {
        guard agent.isCloseProtected else { return false }
        showMessage(title: "Close \(agent.title)", message: CloseProtection.refusal(agent.title))
        return true
    }

    /// Stops the open agent, or closes it when it has exited, after asking with letters.
    func endSelected() {
        guard let agent = selectedAgent, !agent.isNative else { return }
        if AgentRowText.isExited(agent), refusesClose(agent) { return }
        #if os(macOS)
            askToEnd(agent, verb: AgentRowText.isExited(agent) ? .close : .stop)
        #endif
    }

    /// Protects the agent from being closed, or clears that. The label is the daemon's: a server
    /// that does not know it yet refuses the write, and says so.
    func toggleCloseProtection(_ agent: Agent) async {
        guard let session, !agent.isNative else { return }
        do {
            try await session.actions.setCloseProtection(agent.id, on: !agent.isCloseProtected)
        } catch let error as RafikiError where error.reason == "invalid_args" {
            showMessage(
                title: "Close protection needs a newer server",
                message: "This server does not let an operator protect an agent from being closed yet.")
        } catch {
            showMessage(
                title: "Could not change the close protection of \(agent.title)",
                message: message(for: error))
        }
    }

    /// Asks before closing every exited agent on the server: the daemon's own sweep is the
    /// authority on what it takes, and this names what the list holds.
    func requestCloseExited() {
        guard let session else { return }
        let count = session.agents.tree.closableExited().count
        let kept = CloseProtection.keptExited(session.agents.tree.protectedExited().count)
        guard count > 0 else {
            showMessage(
                title: "No exited agents to close", message: kept ?? "There is nothing to close.")
            return
        }
        dialog = .confirmCloseExited(count: count, kept: kept)
    }

    /// Closes every exited agent the caller owns. Nothing is stopped: the daemon sweeps only
    /// rows that have already exited.
    func closeAllExited() async {
        guard let session else { return }
        do {
            let sweep = try await session.actions.closeAllExited()
            let kept = CloseProtection.keptExited(sweep.kept.count)
            guard !sweep.closed.isEmpty else {
                showMessage(
                    title: "No exited agents to close", message: kept ?? "There is nothing to close.")
                return
            }
            showMessage(
                title: "Closed \(AgentActionText.exitedPhrase(sweep.closed.count))",
                message: ["Their transcripts are kept.", kept].compactMap(\.self)
                    .joined(separator: "\n"))
        } catch {
            showMessage(title: "Could not close the exited agents", message: message(for: error))
        }
    }

    func requestSignOut(_ server: ServerProfile) {
        dialog = .confirmSignOut(server: server)
    }

    func requestRemove(_ server: ServerProfile) {
        dialog = .confirmRemove(server: server)
    }

    func resume(_ agent: Agent) async {
        guard let session, !agent.isNative else { return }
        do {
            try await session.actions.resume(agent.id)
        } catch {
            showMessage(title: "Could not resume \(agent.title)", message: message(for: error))
        }
    }

    func stop(_ agent: Agent, includingDescendants: Bool) async {
        guard let session, !agent.isNative else { return }
        do {
            try await session.actions.kill(agent.id, includingDescendants: includingDescendants)
        } catch {
            showMessage(title: "Could not stop \(agent.title)", message: message(for: error))
        }
        pruneSelection()
    }

    func close(_ agent: Agent, includingDescendants: Bool) async {
        guard let session, !agent.isNative else { return }
        do {
            let warning = try await session.actions.close(
                agent.id, includingDescendants: includingDescendants)
            if let warning {
                showMessage(title: "Close \(agent.title)", message: warning)
            }
        } catch {
            showMessage(title: "Could not close \(agent.title)", message: message(for: error))
        }
        pruneSelection()
    }

    func showMessage(title: String, message: String) {
        dialog = .message(title: title, message: message)
    }

    private func subagentCount(for agent: Agent) -> Int {
        session?.agents.tree.subagents(of: agent.id).count ?? 0
    }

    private func pruneSelection() {
        guard let selectedAgentID, let session else { return }
        if session.agents.tree.agent(selectedAgentID) == nil {
            dropGoneAgent()
        }
    }

    // MARK: - Session work

    private func withLifecycle<T>(_ operation: @MainActor () async -> T) async -> T {
        await acquireLifecycle()
        defer { releaseLifecycle() }
        let result = await operation()
        await watchOtherServers()
        return result
    }

    /// Follows the questions of every signed-in server but the open one. It runs after
    /// each change to the servers, because any of them can add or drop one.
    private func watchOtherServers() async {
        let targets = servers.servers.compactMap { server -> OtherServerQuestions.Target? in
            guard server.id != session?.server.id,
                let token = (try? servers.token(for: server.id)) ?? nil
            else { return nil }
            return .init(server: server.id, url: server.url, token: token)
        }
        await otherQuestions.watch(targets) { [cache] id in
            await cache.questions(server: id)?.value ?? []
        }
    }

    private func acquireLifecycle() async {
        if !lifecycleHeld {
            lifecycleHeld = true
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lifecycleQueue.append(continuation)
        }
    }

    private func releaseLifecycle() {
        if lifecycleQueue.isEmpty {
            lifecycleHeld = false
        } else {
            let next = lifecycleQueue.removeFirst()
            next.resume()
        }
    }

    private func syncLocked(generation gen: Int) async {
        guard gen == generation else { return }
        noteActiveServer()
        let active = servers.active
        let token: String?
        if let active {
            do {
                token = try servers.token(for: active.id)
            } catch {
                token = nil
                showMessage(title: "Could not read the token", message: message(for: error))
            }
        } else {
            token = nil
        }
        activeTokenMissing = active != nil && token == nil
        let previous = session
        if let current = previous {
            session = nil
            isOpeningSession = false
            let replacing = token != nil && active?.id == current.server.id
            #if os(macOS)
                mac.sessionClosed(replacing: replacing)
            #endif
            await current.close()
            guard gen == generation else { return }
        }
        guard let active, let token else {
            isOpeningSession = false
            if previous == nil {
                #if os(macOS)
                    mac.sessionClosed(replacing: false)
                #endif
            }
            return
        }
        guard servers.active?.id == active.id else {
            #if os(macOS)
                mac.sessionClosed(replacing: false)
            #endif
            return
        }
        isOpeningSession = true
        do {
            let opened = try await ServerSession.open(
                server: active, token: token, cache: cache,
                pathChanges: NetworkPath.changes())
            guard gen == generation, servers.active?.id == active.id else {
                await opened.close()
                return
            }
            session = opened
            isOpeningSession = false
            activeTokenMissing = false
            attachClients(of: opened, serverID: active.id)
            ensureComposer(for: selectedAgentID)
            #if os(macOS)
                mac.sessionOpened(opened)
            #else
                opened.notices.onChange = { [weak self] in self?.seeOpenAgent() }
            #endif
            opened.resume()
        } catch {
            guard gen == generation else { return }
            isOpeningSession = false
            #if os(macOS)
                mac.sessionClosed(replacing: false)
            #endif
            showMessage(title: "Could not open the server", message: message(for: error))
        }
    }

    private func closeSessionLocked() async {
        guard let current = session else { return }
        session = nil
        isOpeningSession = false
        #if os(macOS)
            mac.sessionClosed(replacing: false)
        #endif
        await current.close()
    }

    private func noteActiveServer() {
        let current = servers.activeID
        guard current != viewServerID else { return }
        viewServerID = current
        if let pendingServerID = pendingAlertServerID, pendingServerID != current {
            clearPendingAlertQuestion()
        }
        selectedAgentID = nil
        clearShownQuestion()
        openSpawn = nil
        agentEdit = nil
        agentClone = nil
    }

    private func clearPendingAlertQuestion() {
        pendingAlertQuestionID = nil
        pendingAlertServerID = nil
        alertQuestionWatch += 1
    }

    private func attachClients(of session: ServerSession, serverID: UUID) {
        if let composers = composersByServer[serverID] {
            for composer in composers.values {
                composer.client = session.client
            }
        }
        if let openSpawn {
            openSpawn.form.client = session.client
        }
        agentEdit?.client = session.client
        agentClone?.client = session.client
    }

    private func ensureComposer(for childID: String?) {
        guard let childID, let serverID = servers.activeID, let session,
            session.server.id == serverID
        else { return }
        var composers = composersByServer[serverID] ?? [:]
        guard composers[childID] == nil else { return }
        composers[childID] = Composer(client: session.client, childID: childID)
        composersByServer[serverID] = composers
    }

    private func message(for error: any Error) -> String {
        let text = error.localizedDescription
        return text.isEmpty ? "The action failed." : text
    }
}
