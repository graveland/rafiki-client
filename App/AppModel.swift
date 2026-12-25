import Foundation
import Observation
import RafikiKit
import RafikiSDK

#if os(macOS)
    import AppKit
#endif

/// A question presented in a sheet. Its identity is the question on the active
/// server, never the session that opened it.
struct ShownQuestion: Identifiable, Equatable {
    let id: String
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
    case epochMismatch(app: Int, daemon: Int?)
}

/// The alert the shell shows for an error, a close warning, a rename prompt or
/// a destructive confirmation.
enum AppDialog {
    case message(title: String, message: String)
    case rename(agent: Agent)
    case confirmStop(agent: Agent, subagentCount: Int)
    case confirmClose(agent: Agent, subagentCount: Int)
    case confirmSignOut(server: ServerProfile)
    case confirmRemove(server: ServerProfile)

    var title: String {
        switch self {
        case .message(let title, _):
            return title
        case .rename(let agent):
            return "Rename \(agent.title)"
        case .confirmStop(let agent, _):
            return AgentActionText.stopTitle(agent)
        case .confirmClose(let agent, _):
            return AgentActionText.closeTitle(agent)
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
        case .rename(let agent):
            return "Enter the new name for \(agent.title)."
        case .confirmStop(let agent, let count):
            return AgentActionText.stopMessage(agent, subagentCount: count)
        case .confirmClose(let agent, let count):
            return AgentActionText.closeMessage(agent, subagentCount: count)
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

/// One app's state: the server list and cache, the active server session, the
/// selected agent, the question on screen, the open spawn form and one
/// composer per opened agent.
@MainActor @Observable
final class AppModel {
    let servers: ServerList
    let cache: DiskCache

    private(set) var session: ServerSession?
    private(set) var activeTokenMissing = false
    private(set) var isOpeningSession = false
    var selectedAgentID: String?
    var shownQuestion: ShownQuestion?
    private(set) var openSpawn: OpenSpawn?
    private(set) var composersByServer: [UUID: [String: Composer]] = [:]
    private(set) var collapsedByServer: [UUID: Set<String>] = [:]
    var dialog: AppDialog?
    var renameText = ""

    #if os(macOS)
        let mac: MacExtras
    #endif

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var viewServerID: UUID?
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
        self.servers = ServerList(defaults: defaults, tokens: tokens ?? KeychainTokenStore())
        if let cache {
            self.cache = cache
        } else {
            let root =
                (try? DiskCache.defaultRoot())
                ?? URL.cachesDirectory.appending(
                    path: "dev.graveland.Rafiki", directoryHint: .isDirectory)
            self.cache = DiskCache(root: root)
        }
        #if os(macOS)
            let extras = MacExtras(defaults: defaults)
            self.mac = extras
            extras.connect(self)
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

        func installWindowOpener(_ open: @escaping @MainActor () -> Void) {
            mac.installWindowOpener(open)
        }

        func revealMainWindow() {
            mac.revealMainWindow()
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
            presentSpawn(prompt: text)
            quickPrompt.text = ""
            mac.hideQuickPrompt()
        }

        @discardableResult
        func openQuestionFromAlert(_ id: String) -> Bool {
            switch QuestionAlerts.openResult(for: id, in: session?.questions.questions ?? []) {
            case .open(let questionID):
                shownQuestion = ShownQuestion(id: questionID)
                revealMainWindow()
                return true
            case .gone:
                showMessage(title: "Question", message: QuestionAlerts.goneMessage)
                revealMainWindow()
                return false
            }
        }

        func openAgentFromQuestionPopup(_ agentID: String) {
            mac.hideQuestionPopup()
            selectAgent(agentID)
            revealMainWindow()
        }

        var canShowNextQuestion: Bool {
            QuestionMenu.next(after: shownQuestionID, in: session?.questions.questions ?? []) != nil
        }

        func showNextQuestion() {
            guard
                let next = QuestionMenu.next(
                    after: shownQuestionID, in: session?.questions.questions ?? []),
                let id = QuestionAlerts.normalizedID(next.id)
            else { return }
            shownQuestion = ShownQuestion(id: id)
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
    }

    func resumeActive() {
        session?.resume()
    }

    func activate(_ id: UUID) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.withLifecycle {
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
    }

    // MARK: - Reading state

    var needsSignIn: Bool {
        guard servers.active != nil else { return false }
        if let session { return session.problem == .signInNeeded }
        return activeTokenMissing
    }

    var gate: SessionGate {
        if let session, case .epochMismatch(let app, let daemon) = session.problem {
            return .epochMismatch(app: app, daemon: daemon)
        }
        if needsSignIn { return .signIn }
        return .none
    }

    var openQuestionCount: Int {
        session?.questions.openCount ?? 0
    }

    var shownQuestionID: String? {
        get { shownQuestion?.id }
        set { shownQuestion = newValue.map(ShownQuestion.init(id:)) }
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

    func collapsedAgents(for serverID: UUID) -> Set<String> {
        collapsedByServer[serverID] ?? []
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
        setSelectedAgent(id)
        ensureComposer(for: id)
    }

    private func setSelectedAgent(_ id: String?) {
        selectedAgentID = id
        #if os(macOS)
            mac.agentSelected(id)
        #endif
    }

    func showQuestion(_ id: String) {
        shownQuestion = ShownQuestion(id: id)
    }

    func closeQuestion() {
        shownQuestion = nil
    }

    func presentSpawn(prompt: String = "") {
        guard let session, session.problem == nil else { return }
        if let openSpawn {
            if !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                openSpawn.form.prompt = prompt
            }
        } else {
            let form = SpawnForm(
                client: session.client, defaults: defaults, server: session.server.id)
            form.prompt = prompt
            openSpawn = OpenSpawn(form: form)
        }
        #if os(macOS)
            mac.revealMainWindow()
        #endif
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

    func toggleCollapsed(serverID: UUID, agentID: String) {
        var set = collapsedByServer[serverID] ?? []
        if !set.insert(agentID).inserted {
            set.remove(agentID)
        }
        collapsedByServer[serverID] = set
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
        let existingToken: String?
        switch editor.mode {
        case .add:
            existingToken = nil
        case .edit(let profile, _):
            existingToken = (try? servers.token(for: profile.id)) ?? nil
        }
        if case .add = editor.mode, typedToken.isEmpty {
            editor.setProblem("Enter a token.")
            return false
        }
        let effectiveToken = typedToken.isEmpty ? existingToken : typedToken
        if !force, let token = effectiveToken {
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
            return await withLifecycle {
                do {
                    try await self.updateServerLocked(
                        profile.id, name: name, url: url, newToken: newToken)
                    return true
                } catch {
                    editor.setProblem(self.message(for: error))
                    return false
                }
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
            if self.session?.server.id == id {
                await self.closeSessionLocked()
            }
            await self.cache.wipe(server: id)
            self.forgetServerContent(id)
            var failure: String?
            do {
                try self.servers.signOut(id)
            } catch {
                failure = self.message(for: error)
            }
            let active = self.servers.activeID == id
            if failure == nil, active {
                self.setSelectedAgent(nil)
                self.shownQuestion = nil
                self.openSpawn = nil
            }
            if active {
                self.generation += 1
                let gen = self.generation
                await self.syncLocked(generation: gen)
            }
            return failure
        }
    }

    @discardableResult
    func remove(_ id: UUID) async -> String? {
        await withLifecycle {
            let wasActive = self.servers.activeID == id
            if self.session?.server.id == id {
                await self.closeSessionLocked()
            }
            await self.cache.wipe(server: id)
            self.forgetServerContent(id)
            var failure: String?
            do {
                try self.servers.remove(id)
            } catch {
                failure = self.message(for: error)
            }
            if wasActive {
                self.generation += 1
                let gen = self.generation
                await self.syncLocked(generation: gen)
            }
            return failure
        }
    }

    private func forgetServerContent(_ id: UUID) {
        composersByServer[id] = nil
        collapsedByServer[id] = nil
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
        if moved {
            if wasActive {
                await closeSessionLocked()
            }
            await cache.wipe(server: id)
            forgetServerContent(id)
            if wasActive {
                setSelectedAgent(nil)
                shownQuestion = nil
                openSpawn = nil
            }
        }
        do {
            try servers.update(id, name: name, url: url)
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
        guard wasActive else { return }
        if moved || urlChanged || newToken != nil {
            generation += 1
            let gen = generation
            await syncLocked(generation: gen)
        }
    }

    // MARK: - Agent actions

    func requestRename(_ agent: Agent) {
        guard !agent.isNative else { return }
        renameText = agent.name
        dialog = .rename(agent: agent)
    }

    func requestStop(_ agent: Agent) {
        guard !agent.isNative, agent.display != .exited else { return }
        dialog = .confirmStop(agent: agent, subagentCount: subagentCount(for: agent))
    }

    func requestClose(_ agent: Agent) {
        guard !agent.isNative else { return }
        dialog = .confirmClose(agent: agent, subagentCount: subagentCount(for: agent))
    }

    func requestSignOut(_ server: ServerProfile) {
        dialog = .confirmSignOut(server: server)
    }

    func requestRemove(_ server: ServerProfile) {
        dialog = .confirmRemove(server: server)
    }

    func rename(_ agent: Agent) async {
        guard let session, !agent.isNative else { return }
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            showMessage(title: "Rename \(agent.title)", message: "Enter a name.")
            return
        }
        do {
            try await session.actions.rename(agent.id, to: name)
        } catch {
            showMessage(title: "Could not rename \(agent.title)", message: message(for: error))
        }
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
        session?.agents.tree.descendants(of: agent.id).count ?? 0
    }

    private func pruneSelection() {
        guard let selectedAgentID, let session else { return }
        if session.agents.tree.agent(selectedAgentID) == nil {
            setSelectedAgent(nil)
        }
    }

    // MARK: - Session work

    private func withLifecycle<T>(_ operation: @MainActor () async -> T) async -> T {
        await acquireLifecycle()
        defer { releaseLifecycle() }
        return await operation()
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
        selectedAgentID = nil
        shownQuestion = nil
        openSpawn = nil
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
