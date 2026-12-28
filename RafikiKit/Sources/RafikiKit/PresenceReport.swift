import Foundation
import RafikiSDK

/// Tells a server that the person is at this computer, where its questions show. Notifications to
/// phones then wait a little for an answer here.
@MainActor
public final class PresenceReport {
    /// A server counts a report for a little longer than this.
    private static let repeats = 4

    private let client: RafikiClient
    private let tick: Duration
    private let isPresent: @MainActor () -> Bool
    private var task: Task<Void, Never>?
    /// Ticks until the next report while the person stays. Nil while away.
    private var untilNext: Int?

    public convenience init(client: RafikiClient, isPresent: @escaping @MainActor () -> Bool) {
        self.init(client: client, tick: .seconds(15), isPresent: isPresent)
    }

    init(client: RafikiClient, tick: Duration, isPresent: @escaping @MainActor () -> Bool) {
        self.client = client
        self.tick = tick
        self.isPresent = isPresent
    }

    isolated deinit { task?.cancel() }

    public func start() {
        guard task == nil else { return }
        let tick = tick
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard await self?.step() == true else { return }
                try? await Task.sleep(for: tick)
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    /// False when the server does not take reports.
    private func step() async -> Bool {
        let present = isPresent()
        guard present || untilNext != nil else { return true }
        if present, let left = untilNext, left > 1 {
            untilNext = left - 1
            return true
        }
        do {
            try await Self.report(client, present)
            untilNext = present ? Self.repeats : nil
        } catch let error as RafikiError where error.kind == .other(.unimplemented) {
            return false
        } catch {
            // The next tick tries again.
            untilNext = present ? nil : 1
        }
        return true
    }

    private nonisolated static func report(_ client: RafikiClient, _ active: Bool) async throws {
        let _: Rafiki_V1_ReportActivityResponse = try await client.call {
            await $0.reportActivity(request: .with { $0.active = active })
        }
    }
}
