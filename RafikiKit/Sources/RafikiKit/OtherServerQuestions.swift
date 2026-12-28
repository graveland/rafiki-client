import Foundation
import Observation
import RafikiSDK

/// The open questions of the servers that are saved but not open: one
/// WatchQuestions stream each and nothing else, so the app can say that another
/// server waits for an answer.
@MainActor @Observable
public final class OtherServerQuestions {
    public struct Target: Equatable, Sendable {
        public let server: UUID
        public let url: URL
        public let token: String

        public init(server: UUID, url: URL, token: String) {
            self.server = server
            self.url = url
            self.token = token
        }
    }

    private struct Watch {
        let target: Target
        let client: RafikiClient
        let store: QuestionStore
    }

    private var watches: [UUID: Watch] = [:]
    @ObservationIgnored private var isPaused = false

    public init() {}

    /// How many questions await the operator on `server`. Nil when it is not
    /// watched or refuses the app, so an old number is not shown as current.
    public func count(for server: UUID) -> Int? {
        guard let store = watches[server]?.store else { return nil }
        if case .failed = store.state { return nil }
        return store.openCount
    }

    /// Which questions await the operator on `server`, or nil when that is not known.
    public func waiting(on server: UUID) -> Set<String>? { watches[server]?.store.waitingIDs }

    /// Watches exactly `targets`. A stream whose address and token are the same
    /// stays open. `held` gives the questions to count until a new one is live.
    public func watch(_ targets: [Target], held: (UUID) async -> [Rafiki_V1_Question]) async {
        for (id, watch) in watches where !targets.contains(watch.target) {
            watch.store.stop()
            watch.client.shutdown()
            watches[id] = nil
        }
        for target in targets where watches[target.server] == nil {
            guard let client = try? RafikiClient(baseURL: target.url, token: target.token) else {
                continue
            }
            let store = QuestionStore(client: client, held: await held(target.server))
            watches[target.server] = Watch(target: target, client: client, store: store)
            if !isPaused { store.start() }
        }
    }

    /// Closes every stream and keeps the counts.
    public func pause() {
        isPaused = true
        for watch in watches.values { watch.store.stop() }
    }

    /// Opens every stream again.
    public func resume() {
        isPaused = false
        for watch in watches.values { watch.store.start() }
    }
}
