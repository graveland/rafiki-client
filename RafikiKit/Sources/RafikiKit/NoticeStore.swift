import Foundation
import Observation
import RafikiPush
import RafikiSDK

/// What the person should know of the agents of one server and need not answer: what an agent says
/// with `notify_operator`, its trouble, and its result. Each one is open until somebody saw it, the
/// trouble is over, or the agent records another result; the server keeps that for all devices.
@MainActor @Observable
public final class NoticeStore {
    /// The open ones, oldest first.
    public private(set) var open: [Rafiki_V1_Notice] = [] {
        didSet { onChange?() }
    }
    /// Whether `open` is up to date.
    public private(set) var isLive = false

    /// Called with each one that is new since the app first asked this server.
    @ObservationIgnored public var onNew: ((Rafiki_V1_Notice) -> Void)?
    /// Called when `open` was read or changed.
    @ObservationIgnored public var onChange: (() -> Void)?
    /// Called with the ID of each one that is no longer open.
    @ObservationIgnored public var onClosed: ((String) -> Void)?

    private let client: RafikiClient
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The last one the app has heard of. Nil until the first list is complete, whose notices are
    /// not new.
    @ObservationIgnored private var last: String?

    public init(client: RafikiClient) { self.client = client }

    isolated deinit { task?.cancel() }

    /// The results that wait to be read, newest first.
    public var results: [Rafiki_V1_Notice] {
        open.filter { PushMessage.Kind(rawValue: $0.kind) == .result }.reversed()
    }

    public func start() {
        task?.cancel()
        let client = client
        task = Task { @MainActor [weak self] in
            var backoff = Backoff(initial: .seconds(1), max: .seconds(60))
            while !Task.isCancelled {
                do {
                    // The open ones come first, and the first heartbeat ends them.
                    var list: [Rafiki_V1_Notice]? = []
                    for try await item in Self.events(client) {
                        guard case .message(let message) = item else { continue }
                        backoff.reset()
                        guard let self else { return }
                        switch message.event {
                        case .notice(let notice):
                            if list != nil { list?.append(notice) } else { arrived(notice) }
                        case .heartbeat:
                            if let complete = list { replace(with: complete) }
                            list = nil
                        case .closed(let id):
                            list?.removeAll { $0.id == id }
                            closed(id)
                        case nil: break
                        }
                    }
                } catch let error as RafikiError
                    where !error.isRetryable && error.kind != .other(.resourceExhausted)
                {
                    // An older server, or a login that ended.
                    self?.isLive = false
                    return
                } catch {}
                guard !Task.isCancelled else { return }
                self?.isLive = false
                try? await Task.sleep(for: backoff.next())
                if self == nil { return }
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        isLive = false
    }

    /// Tells the server that the person saw these, so that no other device tells of them.
    public func see(_ notices: [Rafiki_V1_Notice]) {
        let client = client
        for notice in notices {
            closed(notice.id)
            // One that could not be told is open again in the next list.
            Task { try? await Self.see(client, notice.id) }
        }
    }

    /// The same for all of one agent, whose conversation the person sees.
    public func see(agent: String) { see(open.filter { $0.agentID == agent }) }

    private func replace(with list: [Rafiki_V1_Notice]) {
        let gone = Set(open.map(\.id)).subtracting(list.map(\.id))
        open = list
        isLive = true
        for id in gone { onClosed?(id) }
        // IDs sort by the time they were made.
        let before = last
        last = max(before ?? "", list.last?.id ?? "")
        guard let before else { return }
        for notice in list where notice.id > before { onNew?(notice) }
    }

    private func arrived(_ notice: Rafiki_V1_Notice) {
        guard notice.id > last ?? "" else { return }
        last = notice.id
        open.append(notice)
        onNew?(notice)
    }

    private func closed(_ id: String) {
        guard open.contains(where: { $0.id == id }) else { return }
        open.removeAll { $0.id == id }
        onClosed?(id)
    }

    private nonisolated static func events(
        _ client: RafikiClient
    ) -> AsyncThrowingStream<StreamItem<Rafiki_V1_NoticeEvent>, Error> {
        let request = Rafiki_V1_WatchNoticesRequest.with {
            $0.afterID = "n_"
            $0.kinds = ["notice", "trouble", "result"]
        }
        return client.stream(request, idle: .seconds(45)) { $0.watchNotices() }
    }

    private nonisolated static func see(_ client: RafikiClient, _ id: String) async throws {
        let _: Rafiki_V1_SeeNoticeResponse = try await client.call {
            await $0.seeNotice(request: .with { $0.id = id })
        }
    }
}
