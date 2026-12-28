import Foundation
import RafikiSDK
import Synchronization
import Testing

@testable import RafikiKit

@MainActor @Suite struct LostPhonesTests {
    @Test func listsThePhonesThatGetNothing() async throws {
        let states = Mutex<[(String, Rafiki_V1_PushDeviceState)]>([
            ("a", .active), ("b", .gone), ("c", .signedOut),
        ])
        let daemon = try await StubServer { request in
            if request.method == "DeletePushDevice" {
                let id = try request.message(Rafiki_V1_DeletePushDeviceRequest.self).id
                states.withLock { $0.removeAll { $0.0 == id } }
                return try .unary(Rafiki_V1_DeletePushDeviceResponse())
            }
            let devices = states.withLock { $0 }.map { id, state in
                Rafiki_V1_PushDevice.with {
                    $0.id = id
                    $0.state = state
                }
            }
            return try .unary(Rafiki_V1_ListPushDevicesResponse.with { $0.devices = devices })
        }
        let client = try RafikiClient(baseURL: daemon.url, token: "token")
        defer { client.shutdown() }
        let store = LostPhones(client: client, interval: .milliseconds(20))
        store.start()
        try await wait { store.phones.map(\.id) == ["b", "c"] }

        // It was opened again.
        states.withLock { $0[1].1 = .active }
        try await wait { store.phones.map(\.id) == ["c"] }

        store.remove(store.phones[0])
        #expect(store.phones.isEmpty)
        try await wait { daemon.requests.contains { $0.method == "DeletePushDevice" } }
        store.stop()
    }

    private func wait(_ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(8)
        while !condition(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }
}
