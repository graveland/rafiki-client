import Foundation
import Observation
import RafikiSDK

/// The task lists of a server. A list is read when a view opens it, and again whenever the server
/// tells that one of its tasks changed, for as long as the view shows it.
@MainActor @Observable
public final class TaskStore {
    /// Every list with its counts, once `showOverview` has read them.
    public private(set) var ledgers: [TaskLedger] = []
    public private(set) var hasLedgers = false
    public private(set) var lists: [String: TaskList] = [:]
    /// The names of closed agents, which the list of agents does not have.
    public private(set) var names: [String: String] = [:]
    /// Whether every task of the server is in `lists`, for a search.
    public private(set) var hasEverything = false
    public private(set) var isLoading = false
    /// Why the overview could not be read.
    public private(set) var error: String?
    /// Why a list could not be read, by its scope.
    public private(set) var listErrors: [String: String] = [:]

    /// How many views show a list.
    @ObservationIgnored private var openLists: [String: Int] = [:]
    @ObservationIgnored private var overviews = 0
    @ObservationIgnored private var changed: Set<String> = []
    @ObservationIgnored private var rereading: Task<Void, Never>?
    @ObservationIgnored private var requestedNames: Set<String> = []
    /// The number of the last read of each list, so that a late answer does not replace a newer one.
    @ObservationIgnored private var reads: [String: Int] = [:]
    @ObservationIgnored private var ledgerRead = 0
    @ObservationIgnored private var everything: Task<Void, Never>?
    @ObservationIgnored private let client: RafikiClient
    @ObservationIgnored private let pause: Duration

    public convenience init(client: RafikiClient) { self.init(client: client, pause: .milliseconds(300)) }

    /// `pause` collects the changes of a burst: an agent that adds ten tasks changes ten.
    init(client: RafikiClient, pause: Duration) {
        self.client = client
        self.pause = pause
    }

    isolated deinit {
        rereading?.cancel()
        everything?.cancel()
    }

    // MARK: - What views show

    /// Reads a list and keeps it up to date until the task that calls this is cancelled.
    public func showList(_ scope: String) async {
        defer { closeList(scope) }
        await openList(scope)
        await Self.untilCancelled()
    }

    /// Reads the counts of every list and keeps them up to date until the task is cancelled.
    public func showOverview() async {
        defer { closeOverview() }
        await openOverview()
        await Self.untilCancelled()
    }

    func openList(_ scope: String) async {
        openLists[scope, default: 0] += 1
        await read(scope)
    }

    func closeList(_ scope: String) {
        guard let count = openLists[scope] else { return }
        openLists[scope] = count > 1 ? count - 1 : nil
    }

    func openOverview() async {
        overviews += 1
        await readLedgers()
    }

    func closeOverview() {
        overviews = max(0, overviews - 1)
        guard overviews == 0 else { return }
        everything?.cancel()
        everything = nil
        // Nobody follows the lists that are not open from here on.
        hasEverything = false
        lists = lists.filter { openLists[$0.key] != nil }
    }

    /// Reads every task there is, once, for a search or a filter.
    public func loadEverything() async {
        guard !hasEverything else { return }
        if everything == nil {
            everything = Task { [weak self] in await self?.readEverything() }
        }
        await everything?.value
    }

    /// Asks for the name of an agent that the list of agents does not have.
    public func loadName(_ id: String) async {
        guard names[id] == nil, requestedNames.insert(id).inserted else { return }
        do {
            names[id] = try await AgentModels.child(client, id: id, closed: true).name
        } catch let error as RafikiError where error.kind == .other(.notFound) {
            names[id] = ""
        } catch {
            requestedNames.remove(id)
        }
    }

    // MARK: - Changes

    /// A task at this path of the memory tree changed: the scope of its list, "tasks", its number.
    func taskChanged(_ path: String) {
        guard let end = path.range(of: ".tasks.", options: .backwards) else { return }
        changed.insert(String(path[..<end.lowerBound]))
        rereadSoon()
    }

    /// The server may have changed anything while nobody listened.
    func connectionOpened() {
        changed.formUnion(openLists.keys)
        if overviews > 0 {
            hasEverything = false
            changed.formUnion(lists.keys)
        }
        guard overviews > 0 || !changed.isEmpty else { return }
        rereadSoon()
    }

    func stop() {
        rereading?.cancel()
        rereading = nil
    }

    private func rereadSoon() {
        guard rereading == nil else { return }
        let pause = pause
        rereading = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            await self?.reread()
        }
    }

    private func reread() async {
        rereading = nil
        let scopes = changed
        changed = []
        if overviews > 0 { await readLedgers() }
        // A read that is under way for everything may have passed this list already.
        let followsAll = overviews > 0 && (hasEverything || everything != nil)
        for scope in scopes.sorted() where openLists[scope] != nil || followsAll {
            await read(scope)
        }
    }

    // MARK: - Reading

    private func read(_ scope: String) async {
        let mine = (reads[scope] ?? 0) + 1
        reads[scope] = mine
        do {
            let rows = try await TaskCalls.rows(client, .with { $0.ledger = scope })
            guard reads[scope] == mine else { return }
            let list = TaskList(scope: scope, rows: rows)
            if lists[scope] != list { lists[scope] = list }
            listErrors[scope] = nil
        } catch {
            guard reads[scope] == mine, let text = Self.text(error) else { return }
            listErrors[scope] = text
        }
    }

    private func readLedgers() async {
        ledgerRead += 1
        let mine = ledgerRead
        isLoading = true
        defer { if mine == ledgerRead { isLoading = false } }
        do {
            let found = try await TaskCalls.ledgers(client)
            guard mine == ledgerRead else { return }
            ledgers = found
            hasLedgers = true
            error = nil
        } catch {
            guard mine == ledgerRead, let text = Self.text(error) else { return }
            self.error = text
        }
    }

    private func readEverything() async {
        defer { everything = nil }
        if !hasLedgers { await readLedgers() }
        let before = reads
        do {
            var found: [Rafiki_V1_TaskRow] = []
            for root in Set(ledgers.compactMap { $0.scope.split(separator: ".").first }).sorted() {
                found += try await TaskCalls.rows(client, .with { $0.scopeUnder = String(root) })
            }
            guard !Task.isCancelled, overviews > 0 else { return }
            for (scope, rows) in Dictionary(grouping: found, by: \.scope)
            where reads[scope] == before[scope] {
                lists[scope] = TaskList(scope: scope, rows: rows)
            }
            hasEverything = true
            error = nil
        } catch {
            if let text = Self.text(error) { self.error = text }
        }
    }

    private static func untilCancelled() async {
        let (stream, continuation) = AsyncStream<Never>.makeStream()
        for await _ in stream {}
        continuation.finish()
    }

    /// Nil when nobody waits for the answer any more.
    private static func text(_ error: any Error) -> String? {
        if error is CancellationError || Task.isCancelled { return nil }
        return (error as? RafikiError)?.message ?? error.localizedDescription
    }
}

private enum TaskCalls {
    static func ledgers(_ client: RafikiClient) async throws -> [TaskLedger] {
        let answer: Rafiki_V1_ListLedgersResponse = try await client.call {
            await $0.listLedgers(request: Rafiki_V1_ListLedgersRequest())
        }
        return answer.ledgers.map(TaskLedger.init)
    }

    /// Every page of the tasks that `request` selects, the dropped ones included.
    static func rows(
        _ client: RafikiClient, _ request: Rafiki_V1_ListTasksRequest
    ) async throws -> [Rafiki_V1_TaskRow] {
        var request = request
        request.includeDropped = true
        var found: [Rafiki_V1_TaskRow] = []
        repeat {
            let page: Rafiki_V1_ListTasksResponse = try await client.call { [request] in
                await $0.listTasks(request: request)
            }
            found += page.tasks
            request.pageToken = page.nextPageToken
        } while !request.pageToken.isEmpty
        return found
    }
}
