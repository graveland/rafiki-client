import CryptoKit
import Foundation
import RafikiPush
import RafikiSDK
import Synchronization
import Testing

@testable import RafikiKit

/// A relay that keeps one phone, and iOS around it: a code goes back to the phone at once.
@MainActor
private final class FakeWorld: PushSystem {
    var allows = true
    var pushToken = "aa"
    var clears = 0
    var delivers = true
    weak var phone: PushPhone?
    var servers: [StubServer] = []

    func authorize() async -> Bool { allows }
    func token() async throws -> String { pushToken }
    func clearNumber() { clears += 1 }
    func deliver(_ code: String) { if delivers { phone?.received(code: code) } }
}

private final class FakeAttester: PhoneAttesting {
    let made = Mutex(0)
    func makeKey() async throws -> String {
        made.withLock {
            $0 += 1
            return Data("key\($0)".utf8).base64EncodedString()
        }
    }
    func attest(_ key: String, hash: Data) async throws -> Data { Data("attest".utf8) }
    func sign(_ key: String, hash: Data) async throws -> Data { Data("sign".utf8) }
}

private final class MemoryPermits: PushPermitStore {
    let held = Mutex<[String: PushPermit]>([:])
    func permits() throws -> [PushPermit] { held.withLock { Array($0.values) } }
    func save(_ permit: PushPermit) throws { held.withLock { $0[permit.permit] = permit } }
    func delete(_ permit: String) throws { held.withLock { _ = $0.removeValue(forKey: permit) } }
    func installID() throws -> String { "install" }
}

/// The relay as a URLProtocol, with the state of its tests behind a lock.
private final class FakeRelay: URLProtocol, @unchecked Sendable {
    struct State {
        var key: String?
        var pending: (key: String, token: String)?
        var token: String?
        var permits: [String: String] = [:]
        var calls: [String] = []
        var isDown = false
        var world: FakeWorld?
    }
    static let states = Mutex<[String: State]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let host = request.url!.host()!
        let name = request.url!.lastPathComponent
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        var world: FakeWorld?
        let (status, answer): (Int, [String: Any]) = Self.states.withLock { states in
            var state = states[host]!
            defer { states[host] = state }
            if state.isDown { return (0, [:]) }
            if name == "challenge" { return (200, ["challenge": "c"]) }
            let envelope = try! JSONSerialization.jsonObject(with: body) as! [String: String]
            let key = envelope["key_id"]!
            let data =
                try! JSONSerialization.jsonObject(with: Data(base64Encoded: envelope["data"]!)!)
                as! [String: String]
            state.calls.append(data["call"]!)
            func refusal(_ code: String) -> (Int, [String: Any]) { (404, ["error": code, "message": code]) }
            if name == "register" {
                state.pending = (key, data["token"]!)
                world = state.world
                return (200, ["expires_in": 600])
            }
            if name == "confirm", let pending = state.pending, pending.key == key, data["code"] == "code" {
                if state.key != key { state.permits = [:] }
                (state.key, state.token, state.pending) = (key, pending.token, nil)
                return (200, [:])
            }
            guard state.key == key else { return refusal("device_unknown") }
            switch name {
            case "token":
                state.pending = (key, data["token"]!)
                world = state.world
                return (200, ["expires_in": 600])
            case "status":
                return (200, ["token_current": state.token == data["token"], "permits": []])
            case "create":
                let permit = "permit-\(key)-\(data["server_key"]!)"
                state.permits[permit] = data["server_key"]
                return (200, ["permit": permit])
            case "revoke":
                state.permits[data["permit"]!] = nil
                return (200, [:])
            default: return refusal("unknown")
            }
        }
        if let world { Task { @MainActor in world.deliver("code") } }
        guard status != 0 else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(
                url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: answer))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
private struct Fixture {
    let host = UUID().uuidString.lowercased() + ".example"
    let world = FakeWorld()
    let attester = FakeAttester()
    let permits = MemoryPermits()
    let defaults = UserDefaults(suiteName: UUID().uuidString)!
    let phone: PushPhone

    init(codeWait: Duration = .seconds(10)) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeRelay.self]
        phone = PushPhone(
            relay: URL(string: "https://\(host)")!, attester: attester, permits: permits, system: world,
            phoneName: "Phone", defaults: defaults, session: URLSession(configuration: configuration),
            codeWait: codeWait)
        world.phone = phone
        let world = world
        FakeRelay.states.withLock { $0[host] = .init(world: world) }
    }

    var relay: FakeRelay.State { FakeRelay.states.withLock { $0[host]! } }
    func changeRelay(_ change: (inout FakeRelay.State) -> Void) {
        FakeRelay.states.withLock { change(&$0[host]!) }
    }

    /// A daemon with a server key made of `key`.
    func daemon(key: UInt8 = 7, off: String = "") async throws -> StubServer {
        let relay = "https://\(host)"
        return try await StubServer { request in
            switch request.method {
            case "GetPushSetup":
                return try .unary(
                    Rafiki_V1_GetPushSetupResponse.with {
                        $0.off = off
                        $0.serverKey = Data(repeating: key, count: 32)
                        $0.relays = [relay]
                        $0.kinds = ["question", "notice", "memory", "trouble", "result", "later"]
                    })
            case "PutPushDevice":
                return try .unary(
                    Rafiki_V1_PutPushDeviceResponse.with { $0.device = .with { $0.id = "device" } })
            case "DeletePushDevice": return try .unary(Rafiki_V1_DeletePushDeviceResponse())
            case "TestPush": return try .error(412, code: "failed_precondition")
            default: return try .error(404, code: "unimplemented")
            }
        }
    }

    /// Keeps the stub, which stops when nothing refers to it.
    func server(_ stub: StubServer) -> PushPhone.Server {
        world.servers.append(stub)
        return .init(profile: ServerProfile(name: "Home", url: stub.url), token: "token")
    }
}

@MainActor @Suite struct PushPhoneTests {
    @Test func turnsOnAndOff() async throws {
        let f = Fixture()
        let daemon = try await f.daemon()
        let server = f.server(daemon)
        try f.permits.save(
            PushPermit(
                permit: "of a deleted app", serverKey: Data(), messageKey: Data(), server: UUID(),
                serverName: "Old"))
        await f.phone.turnOn(server)
        #expect(f.phone.state(of: server.profile.id) == .on)
        #expect(try f.permits.permits().count == 1)
        #expect(f.relay.calls == ["register", "confirm", "permit"])
        let put = try #require(daemon.requests.last { $0.method == "PutPushDevice" })
            .message(Rafiki_V1_PutPushDeviceRequest.self)
        let permit = try #require(try f.permits.permits().first)
        #expect(
            put.permit == permit.permit && put.kinds == ["question", "notice", "memory", "trouble", "result"]
                && put.badge)
        #expect(put.installID == "install" && put.name == "Phone" && put.relay == "https://\(f.host)")
        let key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: permit.messageKey)
        #expect(put.messageKey == key.publicKey.rawRepresentation)
        #expect(permit.server == server.profile.id && permit.serverKey == Data(repeating: 7, count: 32))
        #expect(await f.phone.test(server) == "failed_precondition")
        #expect(f.phone.number { _ in 3 } == 3)
        #expect(f.phone.number { _ in nil } == nil, "unknown is not zero")
        await f.phone.setShowsNumber(false, servers: [server])
        #expect(f.phone.number { _ in 3 } == nil && f.world.clears == 1)
        await f.phone.setShowsNumber(true, servers: [server])
        await f.phone.setTakes(.notice, false, servers: [server])
        await f.phone.setTakes(.trouble, false, servers: [server])
        let last = try #require(daemon.requests.last { $0.method == "PutPushDevice" })
            .message(Rafiki_V1_PutPushDeviceRequest.self)
        #expect(last.kinds == ["question", "memory", "result"] && last.badge)

        await f.phone.turnOff(server)
        #expect(f.phone.state(of: server.profile.id) == .off && !f.phone.isOn(server.profile.id))
        #expect(try f.permits.permits().isEmpty && f.relay.permits.isEmpty && f.world.clears == 2)
        #expect(daemon.requests.contains { $0.method == "DeletePushDevice" })
    }

    @Test func keepsItsKeysWhenNothingChanged() async throws {
        let f = Fixture()
        let server = f.server(try await f.daemon())
        await f.phone.turnOn(server)
        let before = try f.permits.permits()
        await f.phone.refresh([server])
        #expect(f.relay.calls.count == 3, "not again so soon")
        await f.phone.refresh([server], force: true)
        #expect(f.relay.calls.suffix(2) == ["status", "permit"])
        #expect(try f.permits.permits() == before)
    }

    @Test func repairsATokenAndALostRegistration() async throws {
        let f = Fixture()
        let server = f.server(try await f.daemon())
        await f.phone.turnOn(server)
        f.world.pushToken = "bb"
        await f.phone.refresh([server], force: true)
        #expect(f.relay.token == "bb" && f.phone.state(of: server.profile.id) == .on)

        f.changeRelay { $0 = .init(world: $0.world) }
        await f.phone.refresh([server], force: true)
        #expect(f.phone.state(of: server.profile.id) == .on)
        #expect(f.attester.made.withLock { $0 } == 2)
        #expect(try f.permits.permits().count == 1, "the old permit is gone from the keychain")
    }

    @Test func givesAPermitBackLater() async throws {
        let f = Fixture()
        let server = f.server(try await f.daemon())
        await f.phone.turnOn(server)
        f.changeRelay { $0.isDown = true }
        await f.phone.forget(server.profile.id, login: nil)
        #expect(f.relay.permits.count == 1)
        f.changeRelay { $0.isDown = false }
        await f.phone.refresh([])
        #expect(f.relay.permits.isEmpty)
    }

    @Test func twoEntriesOfOneServerShareAPermit() async throws {
        let f = Fixture()
        let daemon = try await f.daemon()
        let (one, two) = (f.server(daemon), f.server(daemon))
        await f.phone.turnOn(one)
        await f.phone.turnOn(two)
        #expect(try f.permits.permits().count == 1)
        #expect(f.phone.number { _ in 2 } == 2, "counted once")
        await f.phone.turnOff(one)
        #expect(f.relay.permits.count == 1 && f.phone.state(of: two.profile.id) == .on)
        await f.phone.turnOff(two)
        #expect(f.relay.permits.isEmpty)
    }

    @Test func saysWhyItDoesNotWork() async throws {
        let f = Fixture(codeWait: .milliseconds(100))
        let old = try await StubServer { _ in try .error(404, code: "unimplemented") }
        let server = f.server(old)
        await f.phone.turnOn(server)
        #expect(
            f.phone.state(of: server.profile.id)
                == .problem("This server needs a newer version of rafiki to send notifications."))
        let off = f.server(try await f.daemon(off: "push notifications are turned off on this server"))
        await f.phone.turnOn(off)
        #expect(
            f.phone.state(of: off.profile.id) == .problem("Push notifications are turned off on this server.")
        )

        let good = f.server(try await f.daemon())
        f.world.allows = false
        await f.phone.turnOn(good)
        #expect(
            f.phone.state(of: good.profile.id)
                == .problem("Notifications for Rafiki are turned off in the Settings app."))
        f.world.allows = true
        f.world.delivers = false
        await f.phone.refresh([good])
        #expect(
            f.phone.state(of: good.profile.id)
                == .problem("Apple did not deliver the test message of the relay. Try again later."))
        #expect(f.phone.isOn(good.profile.id), "it stays turned on and is tried again")
        f.world.delivers = true
        await f.phone.refresh([good])
        #expect(f.phone.state(of: good.profile.id) == .on)
    }
}
