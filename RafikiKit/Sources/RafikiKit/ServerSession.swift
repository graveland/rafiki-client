import Foundation
import Network
import Observation
import RafikiSDK
import SwiftProtobuf
import Synchronization

public enum SessionProblem: Equatable, Sendable {
    case signInNeeded
    case versionMismatch(VersionMismatch)
    case other(RafikiError)
}

/// One active server: the client, both stores, the open transcripts and their
/// cache.
@MainActor @Observable
public final class ServerSession {
    public let server: ServerProfile
    public let client: RafikiClient
    public let agents: AgentStore
    public let questions: QuestionStore
    public let actions: AgentActions
    public let memory: MemoryReview
    public let notices: NoticeStore
    public let tasks: TaskStore
    /// Empty on a phone, which looks after itself.
    public let phones: LostPhones
    public let memories: MemoryBrowser
    public private(set) var problem: SessionProblem?
    /// The age of what is drawn from the cache. Nil while live.
    public private(set) var cachedAt: Date?

    public var isOnline: Bool { agents.state == .live && problem == nil }

    @ObservationIgnored private let cache: DiskCache
    @ObservationIgnored private let pathChanges: AsyncStream<Void>
    @ObservationIgnored private let resumeDelay: Duration
    @ObservationIgnored private let saveDelay: Duration
    @ObservationIgnored private let loadTranscript: @Sendable (String) async -> Cached<[Rafiki_V1_Event]>?
    @ObservationIgnored private var transcripts: [String: TranscriptSession] = [:]
    @ObservationIgnored private var pendingOpens: [String: Set<Int>] = [:]
    @ObservationIgnored private var nextOpenToken = 0
    @ObservationIgnored private var savedAgents: Rafiki_V1_ListChildrenResponse?
    @ObservationIgnored private var savedQuestions: [Rafiki_V1_Question] = []
    @ObservationIgnored private var savedTranscripts: [String: [Rafiki_V1_Event]] = [:]
    @ObservationIgnored private var resumeTask: Task<Void, Never>?
    @ObservationIgnored private var saveTimer: Task<Void, Never>?
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var pathTask: Task<Void, Never>?
    @ObservationIgnored private var problemObservation = 0
    @ObservationIgnored private var saveObservation = 0
    @ObservationIgnored private var active = false
    @ObservationIgnored private var closed = false
    @ObservationIgnored private var wasOnline = false

    /// Reads the cache first, so the first frame has content. Nothing starts.
    public static func open(
        server: ServerProfile, token: String, cache: DiskCache,
        pathChanges: AsyncStream<Void>
    ) async throws -> ServerSession {
        try await ServerSession(
            server: server, token: token, cache: cache, pathChanges: pathChanges,
            resumeDelay: .seconds(1), saveDelay: .seconds(2))
    }

    init(
        server: ServerProfile, token: String, cache: DiskCache, pathChanges: AsyncStream<Void>,
        resumeDelay: Duration, saveDelay: Duration,
        transcriptLoader: (@Sendable (String) async -> Cached<[Rafiki_V1_Event]>?)? = nil
    ) async throws {
        let client = try RafikiClient(baseURL: server.url, token: token)
        let cachedAgents = await cache.agents(server: server.id)
        let cachedQuestions = await cache.questions(server: server.id)
        let agents = AgentStore(client: client, held: cachedAgents?.value)
        let questions = QuestionStore(client: client, held: cachedQuestions?.value ?? [])
        let dates = [cachedAgents?.savedAt, cachedQuestions?.savedAt].compactMap { $0 }
        self.server = server
        self.client = client
        self.cache = cache
        self.pathChanges = pathChanges
        self.resumeDelay = resumeDelay
        self.saveDelay = saveDelay
        self.loadTranscript =
            transcriptLoader
            ?? { childID in await cache.transcript(server: server.id, childID: childID) }
        self.agents = agents
        self.questions = questions
        self.actions = AgentActions(client: client, agents: agents)
        self.memory = MemoryReview(client: client)
        self.notices = NoticeStore(client: client)
        self.tasks = TaskStore(client: client)
        self.phones = LostPhones(client: client)
        self.memories = MemoryBrowser(client: client)
        self.problem = nil
        self.cachedAt = dates.min()
        self.savedAgents = cachedAgents?.value
        self.savedQuestions = questions.questions
        memory.onTaskChange = { [weak tasks] path in
            if let path { tasks?.taskChanged(path) } else { tasks?.connectionOpened() }
        }
        startPathWatch()
    }

    isolated deinit {
        resumeTask?.cancel()
        saveTimer?.cancel()
        pathTask?.cancel()
    }

    /// Starts or restarts both stores and every open transcript. Calls within
    /// the delay collapse into one run after the last call.
    public func resume() {
        guard !closed else { return }
        resumeTask?.cancel()
        let delay = resumeDelay
        resumeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            guard let session = self else { return }
            session.beginResume()
        }
    }

    /// Stops everything, keeps what is drawn and saves the cache.
    public func suspend() {
        guard !closed else { return }
        resumeTask?.cancel()
        resumeTask = nil
        saveTimer?.cancel()
        saveTimer = nil
        let live = currentLive()
        let online = isOnline
        let leftAt = Date()
        active = false
        agents.stop()
        questions.stop()
        memory.stop()
        notices.stop()
        tasks.stop()
        phones.stop()
        for transcript in transcripts.values {
            transcript.stop()
        }
        recompute()
        if online {
            cachedAt = leftAt
        }
        enqueueSave(makeSaveJob(live: live))
    }

    /// Suspends, waits for the last save, then shuts the client down. Unusable afterwards.
    public func close() async {
        if closed {
            await pendingSave?.value
            return
        }
        resumeTask?.cancel()
        resumeTask = nil
        saveTimer?.cancel()
        saveTimer = nil
        let live = currentLive()
        let online = isOnline
        let leftAt = Date()
        active = false
        agents.stop()
        questions.stop()
        memory.stop()
        notices.stop()
        tasks.stop()
        phones.stop()
        for transcript in transcripts.values {
            transcript.stop()
        }
        recompute()
        if online {
            cachedAt = leftAt
        }
        enqueueSave(makeSaveJob(live: live))
        closed = true
        stopPathWatch()
        let pending = pendingSave
        await pending?.value
        client.shutdown()
    }

    /// The same object while the transcript stays open.
    public func openTranscript(_ childID: String) async -> TranscriptSession {
        if let existing = transcripts[childID] { return existing }
        guard !closed else { return TranscriptSession(client: client, childID: childID) }
        let token = nextOpenToken
        nextOpenToken += 1
        pendingOpens[childID, default: []].insert(token)
        let cached = await loadTranscript(childID)
        let pending = pendingOpens[childID]?.remove(token) != nil
        if pendingOpens[childID]?.isEmpty == true {
            pendingOpens.removeValue(forKey: childID)
        }
        guard pending, !closed else {
            return TranscriptSession(client: client, childID: childID)
        }
        if let existing = transcripts[childID] { return existing }
        let transcript = TranscriptSession(
            client: client, childID: childID, held: cached?.value ?? [])
        transcripts[childID] = transcript
        savedTranscripts[childID] = transcript.transcript.held
        if let cached, !isOnline {
            cachedAt = min(cachedAt ?? cached.savedAt, cached.savedAt)
        }
        if active {
            transcript.start()
        }
        recompute()
        armProblemObservation()
        armSaveObservation()
        return transcript
    }

    public func closeTranscript(_ childID: String) {
        pendingOpens.removeValue(forKey: childID)
        guard !closed, let transcript = transcripts[childID] else { return }
        let events = transcript.transcript.held
        let changed = savedTranscripts[childID] != events
        if changed || transcript.phase == .live {
            savedTranscripts[childID] = events
            enqueueSave(.transcript(TranscriptSave(childID: childID, events: events)))
        } else {
            savedTranscripts.removeValue(forKey: childID)
        }
        transcripts.removeValue(forKey: childID)
        transcript.stop()
        recompute()
        armProblemObservation()
        armSaveObservation()
    }

    /// The agents as the task lists need them.
    public var taskPeople: TaskPeople {
        TaskPeople(tree: agents.tree, isComplete: agents.state == .live)
    }

    // MARK: - Running

    private func beginResume() {
        guard !closed else { return }
        resumeTask = nil
        if case .other = problem {
            problem = nil
        }
        active = true
        agents.start()
        questions.start()
        memory.start()
        notices.start()
        #if os(macOS)
            phones.start()
        #endif
        for transcript in transcripts.values {
            transcript.start()
        }
        armProblemObservation()
        armSaveObservation()
    }

    private func startPathWatch() {
        guard !closed, pathTask == nil else { return }
        let stream = pathChanges
        pathTask = Task { @MainActor [weak self] in
            for await _ in stream {
                guard !Task.isCancelled else { return }
                guard let session = self else { return }
                session.pathChanged()
            }
        }
    }

    private func stopPathWatch() {
        pathTask?.cancel()
        pathTask = nil
    }

    private func pathChanged() {
        guard !closed, active else { return }
        resume()
    }

    /// Stops the connections but keeps what is drawn.
    private func stopEverything() {
        active = false
        agents.stop()
        questions.stop()
        memory.stop()
        notices.stop()
        tasks.stop()
        phones.stop()
        for transcript in transcripts.values {
            transcript.stop()
        }
    }

    // MARK: - Problem

    private func recompute() {
        guard !closed else { return }
        let wasOnline = self.wasOnline || isOnline
        if let found = currentProblem() {
            problem = found
            if Self.stopsEverything(found) {
                if active && wasOnline {
                    cachedAt = Date()
                }
                stopEverything()
            }
        } else {
            switch problem {
            case .signInNeeded, .versionMismatch:
                if agents.state == .live || questions.state == .live {
                    problem = nil
                }
            default:
                problem = nil
            }
        }
        if isOnline {
            cachedAt = nil
        } else if wasOnline, cachedAt == nil {
            cachedAt = Date()
        }
        self.wasOnline = isOnline
    }

    private func currentProblem() -> SessionProblem? {
        var problems: [SessionProblem] = []
        if case .failed(let error) = agents.state {
            problems.append(Self.classify(error))
        }
        if case .failed(let error) = questions.state {
            problems.append(Self.classify(error))
        }
        for transcript in transcripts.values {
            guard case .failed(let error) = transcript.phase else { continue }
            // A transcript shows its own error; only a sign-in refusal or a
            // version mismatch is the whole session's problem.
            switch Self.classify(error) {
            case .signInNeeded, .versionMismatch:
                problems.append(Self.classify(error))
            case .other:
                continue
            }
        }
        if let mismatch = problems.first(where: Self.isVersionMismatch) {
            return mismatch
        }
        if problems.contains(.signInNeeded) { return .signInNeeded }
        return problems.first
    }

    private static func classify(_ error: RafikiError) -> SessionProblem {
        if let mismatch = VersionMismatch(error) { return .versionMismatch(mismatch) }
        switch error.kind {
        case .unauthenticated:
            return .signInNeeded
        default:
            return .other(error)
        }
    }

    private static func isVersionMismatch(_ problem: SessionProblem) -> Bool {
        if case .versionMismatch = problem { return true }
        return false
    }

    private static func stopsEverything(_ problem: SessionProblem) -> Bool {
        switch problem {
        case .signInNeeded, .versionMismatch:
            return true
        case .other:
            return false
        }
    }

    private func armProblemObservation() {
        guard !closed else { return }
        problemObservation += 1
        let id = problemObservation
        withObservationTracking {
            _ = agents.state
            _ = questions.state
            for transcript in transcripts.values {
                _ = transcript.phase
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let session = self, !session.closed, session.problemObservation == id else {
                    return
                }
                session.recompute()
                session.armProblemObservation()
            }
        }
    }

    // MARK: - Cache

    private struct TranscriptSave: Sendable {
        let childID: String
        let events: [Rafiki_V1_Event]
    }

    private struct LiveSources: Sendable {
        let agents: Bool
        let questions: Bool
        let transcripts: Set<String>
    }

    private enum SaveJob: Sendable {
        case snapshot(
            agents: Rafiki_V1_ListChildrenResponse?, questions: [Rafiki_V1_Question]?,
            transcripts: [TranscriptSave])
        case transcript(TranscriptSave)
    }

    private func currentLive() -> LiveSources {
        var liveTranscripts: Set<String> = []
        for (id, transcript) in transcripts where transcript.phase == .live {
            liveTranscripts.insert(id)
        }
        return LiveSources(
            agents: agents.state == .live, questions: questions.state == .live,
            transcripts: liveTranscripts)
    }

    /// Writes only what was live at snapshot time or changed since the last
    /// save or cache read, so a file's timestamp stays the time its content
    /// was last saved.
    private func makeSaveJob(live: LiveSources) -> SaveJob {
        let agentsValue: Rafiki_V1_ListChildrenResponse?
        if agents.snapshot != savedAgents || live.agents {
            agentsValue = agents.snapshot
            savedAgents = agents.snapshot
        } else {
            agentsValue = nil
        }
        let questionsValue: [Rafiki_V1_Question]?
        if questions.questions != savedQuestions || live.questions {
            questionsValue = questions.questions
            savedQuestions = questions.questions
        } else {
            questionsValue = nil
        }
        var saves: [TranscriptSave] = []
        for (id, transcript) in transcripts {
            let held = transcript.transcript.held
            let changed = savedTranscripts[id] != held
            guard changed || live.transcripts.contains(id) else { continue }
            savedTranscripts[id] = held
            saves.append(TranscriptSave(childID: id, events: held))
        }
        return .snapshot(agents: agentsValue, questions: questionsValue, transcripts: saves)
    }

    private func armSaveObservation() {
        guard !closed, active else { return }
        saveObservation += 1
        let id = saveObservation
        withObservationTracking {
            _ = agents.snapshot
            _ = questions.questions
            for transcript in transcripts.values {
                _ = transcript.transcript.held
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let session = self, !session.closed else { return }
                if session.saveObservation == id {
                    session.noteChange()
                } else {
                    session.droppedChange()
                }
            }
        }
    }

    private func noteChange() {
        guard active else { return }
        armSaveObservation()
        scheduleSave()
    }

    /// A queued change from an observation that has already been re-armed;
    /// the new arm covers later changes, and this one still asks for a save.
    private func droppedChange() {
        guard active else { return }
        scheduleSave()
    }

    private func scheduleSave() {
        guard !closed else { return }
        saveTimer?.cancel()
        let delay = saveDelay
        saveTimer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            guard let session = self else { return }
            session.saveNow()
        }
    }

    private func saveNow() {
        guard !closed else { return }
        saveTimer = nil
        enqueueSave(makeSaveJob(live: currentLive()))
    }

    private func enqueueSave(_ job: SaveJob) {
        guard !closed else { return }
        let previous = pendingSave
        let cache = cache
        let server = server.id
        pendingSave = Task {
            await previous?.value
            switch job {
            case .snapshot(let agents, let questions, let transcripts):
                if let agents {
                    await cache.saveAgents(agents, server: server)
                }
                if let questions {
                    await cache.saveQuestions(questions, server: server)
                }
                for transcript in transcripts {
                    await cache.saveTranscript(
                        transcript.events, server: server, childID: transcript.childID)
                }
            case .transcript(let transcript):
                await cache.saveTranscript(
                    transcript.events, server: server, childID: transcript.childID)
            }
        }
    }

}

/// The network path's changes: yields when a satisfied path becomes a
/// different one, or returns after being lost. Never for the first path.
public enum NetworkPath {
    public static func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        let monitor = NWPathMonitor()
        let tracker = PathTracker()
        monitor.pathUpdateHandler = { path in
            if tracker.update(path) {
                continuation.yield()
            }
        }
        continuation.onTermination = { _ in monitor.cancel() }
        monitor.start(queue: DispatchQueue(label: "dev.graveland.rafiki.path"))
        return stream
    }
}

private final class PathTracker: Sendable {
    private struct Interface: Equatable, Sendable {
        let index: Int
        let type: String
        let name: String
    }

    private struct Signature: Equatable, Sendable {
        let interfaces: [Interface]
        let gateways: [String]
    }

    private struct Seen: Sendable {
        var hasSatisfied = false
        var signature: Signature?
    }

    private let seen = Mutex(Seen())

    /// Returns true when the path should be reported.
    func update(_ path: NWPath) -> Bool {
        guard path.status == .satisfied else {
            seen.withLock { $0.signature = nil }
            return false
        }
        let signature = Self.signature(of: path)
        return seen.withLock { state in
            defer {
                state.hasSatisfied = true
                state.signature = signature
            }
            if let previous = state.signature {
                return previous != signature
            }
            return state.hasSatisfied
        }
    }

    private static func signature(of path: NWPath) -> Signature {
        let interfaces = path.availableInterfaces
            .map { Interface(index: $0.index, type: "\($0.type)", name: $0.name) }
            .sorted { ($0.index, $0.name) < ($1.index, $1.name) }
        let gateways = path.gateways.map { "\($0)" }.sorted()
        return Signature(interfaces: interfaces, gateways: gateways)
    }
}
