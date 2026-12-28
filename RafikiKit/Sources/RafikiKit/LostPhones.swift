import Foundation
import Observation
import RafikiSDK

/// The phones that a server can no longer notify. Such a phone looks normal and stays silent, so
/// the person has to be told on another device.
@MainActor @Observable
public final class LostPhones {
    public private(set) var phones: [Rafiki_V1_PushDevice] = []

    private let client: RafikiClient
    /// The server does not tell of a change.
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private var task: Task<Void, Never>?

    public convenience init(client: RafikiClient) { self.init(client: client, interval: .seconds(300)) }

    init(client: RafikiClient, interval: Duration) {
        self.client = client
        self.interval = interval
    }

    isolated deinit { task?.cancel() }

    public func start() {
        task?.cancel()
        let (client, interval) = (client, interval)
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    let all = try await Self.list(client)
                    guard !Task.isCancelled, let self else { return }
                    let lost = all.filter { $0.state == .gone || $0.state == .signedOut }
                    if lost != phones { phones = lost }
                } catch let error as RafikiError where error.kind == .other(.unimplemented) {
                    return
                } catch {}
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }

    /// For a phone that is not used any more. One that is adds itself again when Rafiki opens on it.
    public func remove(_ phone: Rafiki_V1_PushDevice) {
        phones.removeAll { $0.id == phone.id }
        let client = client
        // One that could not be removed is in the next list.
        Task { try? await Self.delete(client, phone.id) }
    }

    private nonisolated static func list(_ client: RafikiClient) async throws -> [Rafiki_V1_PushDevice] {
        let response: Rafiki_V1_ListPushDevicesResponse = try await client.call {
            await $0.listPushDevices(request: .init())
        }
        return response.devices
    }

    private nonisolated static func delete(_ client: RafikiClient, _ id: String) async throws {
        let _: Rafiki_V1_DeletePushDeviceResponse = try await client.call {
            await $0.deletePushDevice(request: .with { $0.id = id })
        }
    }
}
