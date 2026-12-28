import Foundation
import RafikiSDK

/// Hears what the agents of one server tell the person without a question (`notify_operator`),
/// for a computer, where the app is running. Phones get the same as notifications.
@MainActor
public final class NoticeWatch {
    /// Called with each new notice, once.
    private let onNotice: @MainActor (Rafiki_V1_Notice) -> Void
    private let client: RafikiClient
    private var task: Task<Void, Never>?
    /// The last notice that arrived, or where the first stream started, so that a new stream starts
    /// with what came since.
    private var last = ""

    public init(client: RafikiClient, onNotice: @escaping @MainActor (Rafiki_V1_Notice) -> Void) {
        self.client = client
        self.onNotice = onNotice
    }

    isolated deinit { task?.cancel() }

    public func start() {
        guard task == nil else { return }
        let client = client
        task = Task { @MainActor [weak self] in
            var backoff = Backoff(initial: .seconds(1), max: .seconds(60))
            while !Task.isCancelled {
                guard let after = self?.last else { return }
                do {
                    for try await item in Self.events(client, after: after) {
                        guard case .message(let event) = item else { continue }
                        backoff.reset()
                        guard let self else { return }
                        if case .notice(let notice) = event.event { arrived(notice) }
                        if last.isEmpty { last = event.startID }
                    }
                } catch let error as RafikiError
                    where !error.isRetryable && error.kind != .other(.resourceExhausted)
                {
                    // An older server, or a login that ended.
                    return
                } catch {}
                try? await Task.sleep(for: backoff.next())
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    /// Tells the server that the person saw a notice here, so that their phone stays silent.
    public func saw(_ notice: Rafiki_V1_Notice) {
        let (client, id) = (client, notice.id)
        // A phone that is told as well does no harm, so a failure is not repeated.
        Task { try? await Self.see(client, id) }
    }

    private func arrived(_ notice: Rafiki_V1_Notice) {
        // IDs sort by the time they were made.
        guard notice.id > last else { return }
        last = notice.id
        onNotice(notice)
    }

    private nonisolated static func events(
        _ client: RafikiClient, after id: String
    ) -> AsyncThrowingStream<StreamItem<Rafiki_V1_NoticeEvent>, Error> {
        client.stream(Rafiki_V1_WatchNoticesRequest.with { $0.afterID = id }, idle: .seconds(45)) {
            $0.watchNotices()
        }
    }

    private nonisolated static func see(_ client: RafikiClient, _ id: String) async throws {
        let _: Rafiki_V1_SeeNoticeResponse = try await client.call {
            await $0.seeNotice(request: .with { $0.id = id })
        }
    }
}
