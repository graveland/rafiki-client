import Dispatch
import Foundation
import Observation
import RafikiSDK
import SwiftProtobuf

private enum Wake: Sendable {
    case event(Rafiki_V1_Event)
    case interrupted
    case followFailed(RafikiError)
    case followEnded
    case tick(Int)
    case refresh(Int)
}

/// The agent rail for one server: the tree, its link state and the last
/// ListChildren answer.
@MainActor @Observable
public final class AgentStore {
    public private(set) var tree: AgentTree
    public private(set) var state: LinkState
    /// The last ListChildren answer, for the cache.
    public private(set) var snapshot: Rafiki_V1_ListChildrenResponse?

    @ObservationIgnored private let client: RafikiClient
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var wakes: AsyncStream<Wake>.Continuation?
    @ObservationIgnored private var runID = 0
    @ObservationIgnored private var nextRefreshID = 0
    @ObservationIgnored private var refreshWaiters: [Int: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private var unlisted: Set<String> = []
    @ObservationIgnored private var unknownCandidates: Set<String> = []
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private var contextLoads: Set<String> = []

    public convenience init(client: RafikiClient, held: Rafiki_V1_ListChildrenResponse? = nil) {
        self.init(client: client, held: held, retryDelay: .milliseconds(500))
    }

    init(client: RafikiClient, held: Rafiki_V1_ListChildrenResponse? = nil, retryDelay: Duration) {
        self.client = client
        self.retryDelay = retryDelay
        self.tree = AgentTree()
        self.state = .stopped
        self.snapshot = nil
        if let held {
            self.tree.seed(held.children)
            self.snapshot = held
        }
    }

    isolated deinit {
        wakes?.finish()
        task?.cancel()
        for (_, waiter) in refreshWaiters { waiter.resume() }
    }

    /// Replaces whatever is running. What is held stays drawn and seeded.
    public func start() {
        task?.cancel()
        wakes?.finish()
        runID += 1
        let generation = runID
        unlisted.removeAll()
        unknownCandidates.removeAll()
        state = snapshot == nil ? .connecting : .reconnecting(attempt: 0)
        let (stream, continuation) = AsyncStream<Wake>.makeStream()
        wakes = continuation
        for id in refreshWaiters.keys.sorted() {
            continuation.yield(.refresh(id))
        }
        let link = AgentLink(self)
        let client = self.client
        let retryDelay = self.retryDelay
        task = Task { @MainActor [link, client, generation, retryDelay, stream, continuation] in
            await AgentRunner.run(
                link: link, client: client, generation: generation, retryDelay: retryDelay,
                wakes: stream, continuation: continuation)
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        runID += 1
        wakes?.finish()
        wakes = nil
        state = .stopped
        resumeWaiters()
    }

    /// One ListChildren now, for pull to refresh and after an action.
    public func refresh() async {
        guard let continuation = wakes else { return }
        let id = nextRefreshID
        nextRefreshID += 1
        await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
            refreshWaiters[id] = waiter
            continuation.yield(.refresh(id))
        }
    }

    /// Reads the context size of an agent that has ended no turn since the store started. The
    /// daemon keeps the last turn of every agent, and a list of agents does not carry its size.
    public func loadContext(_ id: String) async {
        guard let agent = tree.agent(id), agent.contextTokens == nil, contextLoads.insert(id).inserted
        else { return }
        defer { contextLoads.remove(id) }
        if let event = await AgentCalls.contextEvent(client, id: id) { tree.applyContext(event) }
    }

    // MARK: - Runner access

    fileprivate func isCurrent(_ generation: Int) -> Bool { runID == generation }

    fileprivate func beginListing(_ generation: Int) {
        guard runID == generation else { return }
        state = snapshot == nil ? .connecting : .reconnecting(attempt: 0)
    }

    fileprivate func seed(_ response: Rafiki_V1_ListChildrenResponse, generation: Int) {
        guard runID == generation else { return }
        tree.seed(response.children)
        snapshot = response
        noteAnswer(response)
        state = .live
    }

    fileprivate func reconcile(_ response: Rafiki_V1_ListChildrenResponse, generation: Int) {
        guard runID == generation else { return }
        tree.reconcile(response.children)
        snapshot = response
        noteAnswer(response)
    }

    fileprivate func setReconnecting(attempt: Int, generation: Int) {
        guard runID == generation else { return }
        state = .reconnecting(attempt: attempt)
    }

    fileprivate func fail(_ error: RafikiError, generation: Int) {
        guard runID == generation else { return }
        state = .failed(error)
    }

    /// Applies one event and reports whether a ListChildren has to run.
    fileprivate func receive(_ event: Rafiki_V1_Event, generation: Int) -> Bool {
        guard runID == generation else { return false }
        let known = tree.agent(event.childID) != nil
        let relist = tree.apply(event)
        guard relist else { return false }
        if case .childSpawned? = event.payload { return true }
        if known { return true }
        if unlisted.contains(event.childID) { return false }
        unknownCandidates.insert(event.childID)
        return true
    }

    fileprivate func completeRefresh(_ id: Int) {
        refreshWaiters.removeValue(forKey: id)?.resume()
    }

    fileprivate func detach(_ generation: Int) {
        guard runID == generation else { return }
        task = nil
        wakes?.finish()
        wakes = nil
        resumeWaiters()
    }

    private func noteAnswer(_ response: Rafiki_V1_ListChildrenResponse) {
        let listed = Set(response.children.map(\.childID))
        for id in unknownCandidates where !listed.contains(id) && tree.agent(id) == nil {
            unlisted.insert(id)
        }
        unknownCandidates.removeAll()
        unlisted.subtract(listed)
        unlisted = Set(unlisted.filter { tree.agent($0) == nil })
    }

    private func resumeWaiters() {
        let pending = refreshWaiters
        refreshWaiters.removeAll()
        for (_, waiter) in pending { waiter.resume() }
    }
}

/// A weak link the runner holds, so the task never keeps the store alive
/// across an await.
@MainActor
private final class AgentLink {
    weak var store: AgentStore?

    init(_ store: AgentStore) {
        self.store = store
    }
}

private enum AgentCalls {
    static func listChildren(_ client: RafikiClient) async throws -> Rafiki_V1_ListChildrenResponse {
        try await client.call { control in
            await control.listChildren(request: Rafiki_V1_ListChildrenRequest())
        }
    }

    /// The last retained event that says how large the agent's context is. The replay has no end
    /// mark, so a pause ends it.
    static func contextEvent(_ client: RafikiClient, id: String) async -> Rafiki_V1_Event? {
        let request = Rafiki_V1_StreamEventsRequest.with {
            $0.subject.child = id
            $0.tier = .durable
            $0.types = ["turn_end", "compaction_boundary"]
            $0.cursor.ordinals = [id: -1]
        }
        var last: Rafiki_V1_Event?
        do {
            for try await item in client.stream(
                request, idle: .seconds(3), open: { $0.streamEvents() })
            {
                if case .message(let event) = item, event.hasOrdinal { last = event }
            }
        } catch {}
        return last
    }
}

private enum AgentPump {
    static func run(
        client: RafikiClient, request: Rafiki_V1_StreamEventsRequest, policy: FollowPolicy,
        continuation: AsyncStream<Wake>.Continuation
    ) async {
        do {
            for try await item in client.follow(request, policy: policy) {
                if Task.isCancelled { return }
                switch item {
                case .event(let event):
                    continuation.yield(.event(event))
                case .interrupted:
                    continuation.yield(.interrupted)
                    return
                }
            }
            if Task.isCancelled { return }
            continuation.yield(.followEnded)
        } catch is CancellationError {
        } catch let error as RafikiError {
            continuation.yield(.followFailed(error))
        } catch {
            continuation.yield(
                .followFailed(RafikiError(.other(.unknown), message: error.localizedDescription)))
        }
    }
}

/// The single timer behind the burst wait and the 60-second backstop.
@MainActor
private struct TickTimer {
    let continuation: AsyncStream<Wake>.Continuation
    private(set) var token = 0
    private var work: DispatchWorkItem?

    init(_ continuation: AsyncStream<Wake>.Continuation) {
        self.continuation = continuation
    }

    mutating func arm(until deadline: ContinuousClock.Instant) {
        work?.cancel()
        token += 1
        let myToken = token
        let (seconds, attoseconds) = (deadline - ContinuousClock.now).components
        let nanos = max(Int64(0), seconds * 1_000_000_000 + attoseconds / 1_000_000_000)
        let continuation = self.continuation
        let item = DispatchWorkItem {
            continuation.yield(.tick(myToken))
        }
        work = item
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .nanoseconds(Int(min(nanos, Int64(Int.max)))), execute: item)
    }

    mutating func cancel() {
        work?.cancel()
        work = nil
        token += 1
    }
}

@MainActor
private enum AgentRunner {
    private static let burstDelay: Duration = .milliseconds(250)
    private static let reconcileEvery: Duration = .seconds(60)
    private static let liveGrace: Duration = .seconds(30)
    private static let floorBack: TimeInterval = 600
    private static let types = [
        "turn_end", "compaction_boundary", "agent_status", "operator_state", "child_renamed", "error",
        "retry",
        "child_spawned", "child_exited", "child_closed",
    ]

    private enum ListOutcome {
        case ok
        case retryable
        case failed(RafikiError)
        case gone
    }

    static func run(
        link: AgentLink, client: RafikiClient, generation: Int, retryDelay: Duration,
        wakes: AsyncStream<Wake>, continuation: AsyncStream<Wake>.Continuation
    ) async {
        var timer = TickTimer(continuation)
        var pumpTask: Task<Void, Never>?
        defer {
            pumpTask?.cancel()
            timer.cancel()
            link.store?.detach(generation)
        }
        var iterator = wakes.makeAsyncIterator()
        var backoff = Backoff(initial: retryDelay, max: .seconds(30))

        func listReconcile() async -> ListOutcome {
            do {
                let response = try await AgentCalls.listChildren(client)
                if Task.isCancelled { return .gone }
                guard link.store?.isCurrent(generation) == true else { return .gone }
                link.store?.reconcile(response, generation: generation)
                return .ok
            } catch is CancellationError {
                return .gone
            } catch let error as RafikiError {
                guard link.store?.isCurrent(generation) == true else { return .gone }
                return error.isRetryable ? .retryable : .failed(error)
            } catch {
                guard link.store?.isCurrent(generation) == true else { return .gone }
                return .failed(RafikiError(.other(.unknown), message: error.localizedDescription))
            }
        }

        while !Task.isCancelled {
            guard link.store?.isCurrent(generation) == true else { return }
            timer.cancel()
            link.store?.beginListing(generation)
            let sentAt = Date()
            let response: Rafiki_V1_ListChildrenResponse
            do {
                response = try await AgentCalls.listChildren(client)
                if Task.isCancelled { return }
            } catch is CancellationError {
                return
            } catch let error as RafikiError {
                if !error.isRetryable {
                    link.store?.fail(error, generation: generation)
                    return
                }
                guard link.store?.isCurrent(generation) == true else { return }
                let wait = backoff.next()
                link.store?.setReconnecting(attempt: backoff.failures, generation: generation)
                timer.cancel()
                timer.arm(until: ContinuousClock.now + wait)
                var woke = false
                while !Task.isCancelled {
                    guard let wake = await iterator.next() else { return }
                    switch wake {
                    case .tick(let token):
                        if token == timer.token { woke = true }
                    case .refresh(let id):
                        let outcome = await listReconcile()
                        link.store?.completeRefresh(id)
                        switch outcome {
                        case .failed(let error):
                            link.store?.fail(error, generation: generation)
                            timer.cancel()
                            return
                        case .gone:
                            timer.cancel()
                            return
                        case .ok:
                            woke = true
                        case .retryable:
                            break
                        }
                    default:
                        break
                    }
                    if woke { break }
                }
                timer.cancel()
                guard woke, !Task.isCancelled else { return }
                continue
            } catch {
                link.store?.fail(
                    RafikiError(.other(.unknown), message: error.localizedDescription),
                    generation: generation)
                return
            }
            guard link.store?.isCurrent(generation) == true else { return }
            link.store?.seed(response, generation: generation)
            let cursor = link.store?.tree.cursor ?? [:]

            let request = followRequest(
                cursor: cursor,
                floor: sentAt.addingTimeInterval(-floorBack))
            var policy = FollowPolicy()
            policy.maxRetries = nil
            let streamStarted = ContinuousClock.now
            pumpTask?.cancel()
            pumpTask = Task.detached {
                await AgentPump.run(
                    client: client, request: request, policy: policy, continuation: continuation)
            }

            var nextReconcile = ContinuousClock.now + reconcileEvery
            timer.arm(until: nextReconcile)
            var burstPending = false
            var interrupted = false

            func scheduleBurst() {
                guard !burstPending else { return }
                burstPending = true
                let due = ContinuousClock.now + burstDelay
                timer.arm(until: min(nextReconcile, due))
            }

            func finishList(_ outcome: ListOutcome, complete: Int? = nil) -> Bool {
                if let complete { link.store?.completeRefresh(complete) }
                switch outcome {
                case .failed(let error):
                    link.store?.fail(error, generation: generation)
                    return false
                case .gone:
                    return false
                case .ok, .retryable:
                    break
                }
                burstPending = false
                nextReconcile = ContinuousClock.now + reconcileEvery
                timer.arm(until: nextReconcile)
                return true
            }

            followLoop: while !Task.isCancelled {
                guard let wake = await iterator.next() else { return }
                switch wake {
                case .event(let event):
                    guard link.store?.isCurrent(generation) == true else { return }
                    if link.store?.receive(event, generation: generation) == true {
                        scheduleBurst()
                    }
                case .interrupted, .followEnded:
                    interrupted = true
                    break followLoop
                case .followFailed(let error):
                    guard link.store?.isCurrent(generation) == true else { return }
                    if !error.isRetryable {
                        link.store?.fail(error, generation: generation)
                        return
                    }
                    interrupted = true
                    break followLoop
                case .tick(let token):
                    guard token == timer.token else { break }
                    let outcome = await listReconcile()
                    if !finishList(outcome) { return }
                case .refresh(let id):
                    let outcome = await listReconcile()
                    if !finishList(outcome, complete: id) { return }
                }
            }

            pumpTask?.cancel()
            timer.cancel()
            if Task.isCancelled { return }
            guard interrupted else { return }
            if ContinuousClock.now - streamStarted >= liveGrace { backoff.reset() }
            let wait = backoff.next()
            guard link.store?.isCurrent(generation) == true else { return }
            link.store?.setReconnecting(attempt: backoff.failures, generation: generation)
            timer.cancel()
            timer.arm(until: ContinuousClock.now + wait)
            var woke = false
            while !Task.isCancelled {
                guard let wake = await iterator.next() else { return }
                switch wake {
                case .tick(let token):
                    if token == timer.token { woke = true }
                case .refresh(let id):
                    let outcome = await listReconcile()
                    link.store?.completeRefresh(id)
                    switch outcome {
                    case .failed(let error):
                        link.store?.fail(error, generation: generation)
                        timer.cancel()
                        return
                    case .gone:
                        timer.cancel()
                        return
                    case .ok:
                        woke = true
                    case .retryable:
                        break
                    }
                default:
                    break
                }
                if woke { break }
            }
            timer.cancel()
            guard woke, !Task.isCancelled else { return }
        }
    }

    private static func followRequest(cursor: [String: Int32], floor: Date)
        -> Rafiki_V1_StreamEventsRequest
    {
        var request = Rafiki_V1_StreamEventsRequest()
        var subject = Rafiki_V1_EventSubject()
        subject.all = true
        request.subject = subject
        request.tier = .durable
        request.types = types
        var eventCursor = Rafiki_V1_EventCursor()
        eventCursor.ordinals = cursor
        eventCursor.floor = timestamp(floor)
        request.cursor = eventCursor
        return request
    }

    private static func timestamp(_ date: Date) -> Google_Protobuf_Timestamp {
        let interval = date.timeIntervalSince1970
        let seconds = Int64(interval.rounded(.down))
        var nanos = Int32(((interval - Double(seconds)) * 1_000_000_000).rounded())
        var stamp = Google_Protobuf_Timestamp()
        stamp.seconds = seconds
        if nanos >= 1_000_000_000 {
            stamp.seconds += 1
            nanos = 0
        }
        stamp.nanos = nanos
        return stamp
    }
}
