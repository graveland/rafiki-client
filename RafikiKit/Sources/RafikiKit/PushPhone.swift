import CryptoKit
import Foundation
import Observation
import RafikiPush
import RafikiSDK

/// What `PushPhone` needs of iOS.
@MainActor
public protocol PushSystem: AnyObject {
    /// Asks for permission the first time. False when the person turned notifications off.
    func authorize() async -> Bool
    /// The push token of this installation, in hex.
    func token() async throws -> String
    /// Sets the number on the icon to nothing.
    func clearNumber()
}

/// Push notifications of this phone: which servers may send them, and the registration with the
/// relay behind that. rafiki's docs/guide/push.md describes the whole.
///
/// Everything goes through `run`, one step after the other, because the relay takes the calls of a
/// phone only in their order.
@MainActor @Observable
public final class PushPhone {
    public enum State: Equatable, Sendable {
        case off
        case working
        case on
        /// Turned on, and not working for this reason.
        case problem(String)
    }

    /// A server to talk to: its entry in the list and the login of this phone there.
    public struct Server: Sendable {
        public let profile: ServerProfile
        public let token: String

        public init(profile: ServerProfile, token: String) {
            self.profile = profile
            self.token = token
        }
    }

    /// What is remembered of a server that is turned on.
    private struct Entry: Codable, Equatable {
        var permit: String?
        var device: String?
    }

    public private(set) var states: [UUID: State] = [:]
    /// Whether the icon shows how many questions wait. One choice for the phone.
    public private(set) var showsNumber: Bool
    /// What the person does not want to be told of on this phone, on any server.
    private var skipped: Set<PushMessage.Kind>

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let permits: any PushPermitStore
    @ObservationIgnored private let relay: PushRelay
    @ObservationIgnored private let system: any PushSystem
    @ObservationIgnored private let phoneName: String
    @ObservationIgnored private let codeWait: Duration
    @ObservationIgnored private var last: Task<Void, Never>?
    @ObservationIgnored private var code: String?
    @ObservationIgnored private var refreshedAt: [UUID: ContinuousClock.Instant] = [:]

    private static let entriesKey = "pushServers"
    private static let phoneKey = "pushPhoneKey"
    private static let revokesKey = "pushRevokes"
    private static let numberKey = "pushHidesNumber"
    private static let skippedKey = "pushSkips"
    /// Where the choice for notices was before there were others.
    private static let noticesKey = "pushSkipsNotices"
    /// The kinds the person can turn off. Questions always come.
    public static let choices: [PushMessage.Kind] = [.result, .trouble, .notice, .memory]
    /// The least time between two checks that nobody asked for.
    private static let refreshInterval = Duration.seconds(600)

    public init(
        relay: URL, attester: any PhoneAttesting, permits: any PushPermitStore, system: any PushSystem,
        phoneName: String, defaults: UserDefaults = .standard, session: URLSession = .shared,
        codeWait: Duration = .seconds(30)
    ) {
        self.relay = PushRelay(address: relay, attester: attester, session: session)
        self.permits = permits
        self.system = system
        self.phoneName = phoneName
        self.defaults = defaults
        self.codeWait = codeWait
        self.showsNumber = !defaults.bool(forKey: Self.numberKey)
        let skipped = defaults.stringArray(forKey: Self.skippedKey) ?? []
        self.skipped = Set(skipped.compactMap(PushMessage.Kind.init(rawValue:)))
        if defaults.bool(forKey: Self.noticesKey) { self.skipped.insert(.notice) }
        for server in entries.keys { states[server] = .on }
    }

    public func state(of server: UUID) -> State { states[server] ?? .off }
    public func isOn(_ server: UUID) -> Bool { entries[server] != nil }

    /// The number that belongs on the icon. Nil when it is turned off, or when `waiting` does not
    /// know how many questions wait on one of the servers.
    public func number(waiting: (UUID) -> Int?) -> Int? {
        // Read for the observer: `entries` is not observed and changes together with it.
        _ = states
        guard showsNumber, !entries.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        for (server, entry) in entries {
            guard let count = waiting(server) else { return nil }
            // Two entries of the list can be one server, which has one permit.
            counts[entry.permit ?? server.uuidString] = count
        }
        return counts.values.reduce(0, +)
    }

    // MARK: - What the person does

    public func turnOn(_ server: Server) async {
        let id = server.profile.id
        if entries[id] == nil { entries[id] = Entry() }
        await run { await self.connect(server) }
    }

    public func turnOff(_ server: Server) async {
        states[server.profile.id] = .working
        await forget(server.profile.id, login: server)
    }

    /// Ends the notifications of a server that is signed out of or removed. The relay is told, so
    /// that they end even when the server cannot be reached.
    public func forget(_ id: UUID, login: Server?) async {
        guard let entry = entries[id] else { return }
        entries[id] = nil
        refreshedAt[id] = nil
        await run {
            if let login, let device = entry.device {
                await Self.withClient(login) { client in
                    try await PushCalls.delete(client, device: device)
                }
            }
            // Two entries of the list can be one server, which has one permit.
            if let permit = entry.permit, !self.entries.values.contains(where: { $0.permit == permit }) {
                self.revokes.append(permit)
                try? self.permits.delete(permit)
                await self.revokeRest()
            }
            if self.entries.isEmpty { self.system.clearNumber() }
            self.states[id] = self.entries[id] == nil ? nil : self.states[id]
        }
    }

    /// Applies a choice for the whole phone to every server.
    public func setShowsNumber(_ shows: Bool, servers: [Server]) async {
        showsNumber = shows
        defaults.set(!shows, forKey: Self.numberKey)
        await refresh(servers, force: true)
        if !shows { system.clearNumber() }
    }

    /// Whether this phone is told of one of `choices`.
    public func takes(_ kind: PushMessage.Kind) -> Bool { !skipped.contains(kind) }

    public func setTakes(_ kind: PushMessage.Kind, _ takes: Bool, servers: [Server]) async {
        if takes { skipped.remove(kind) } else { skipped.insert(kind) }
        defaults.set(skipped.map(\.rawValue).sorted(), forKey: Self.skippedKey)
        defaults.removeObject(forKey: Self.noticesKey)
        await refresh(servers, force: true)
    }

    /// Asks a server for a test notification. Returns what went wrong.
    public func test(_ server: Server) async -> String? {
        var problem: String?
        await run {
            guard let device = self.entries[server.profile.id]?.device else {
                problem = "This phone is not registered with the server."
                return
            }
            problem = await Self.withClient(server) { client in
                try await PushCalls.test(client, device: device)
            }
        }
        return problem
    }

    // MARK: - What happens by itself

    /// Checks the servers that are turned on and repairs what does not fit any more: another push
    /// token, a permit the relay lost, a new login. Call it when the app comes to the front and
    /// after a sign-in, which is what `force` is for.
    public func refresh(_ servers: [Server], force: Bool = false) async {
        for server in servers where entries[server.profile.id] != nil {
            let id = server.profile.id
            if !force, states[id] == .on, let at = refreshedAt[id], .now - at < Self.refreshInterval {
                continue
            }
            await run {
                guard self.entries[id] != nil else { return }
                await self.connect(server)
            }
        }
        await run { await self.revokeRest() }
    }

    /// Takes the code that the relay sent to this phone.
    public func received(code: String) { self.code = code }

    // MARK: - Steps

    private func run(_ step: @escaping @MainActor () async -> Void) async {
        let before = last
        let task = Task { @MainActor in
            await before?.value
            await step()
        }
        last = task
        await task.value
    }

    private func connect(_ server: Server) async {
        let id = server.profile.id
        if states[id] != .on { states[id] = .working }
        do {
            try await connectOrThrow(server)
            refreshedAt[id] = .now
            if entries[id] != nil { states[id] = .on }
        } catch {
            guard entries[id] != nil else { return }
            states[id] = .problem(Self.text(error))
        }
    }

    private struct Refusal: Error, LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private func connectOrThrow(_ server: Server) async throws {
        guard await system.authorize() else {
            throw Refusal("Notifications for Rafiki are turned off in the Settings app.")
        }
        let client = try RafikiClient(baseURL: server.profile.url, token: server.token)
        defer { client.shutdown() }
        let setup: Rafiki_V1_GetPushSetupResponse
        do {
            setup = try await PushCalls.setup(client)
        } catch let error as RafikiError where error.kind == .other(.unimplemented) {
            throw Refusal("This server needs a newer version of rafiki to send notifications.")
        }
        guard setup.off.isEmpty else {
            throw Refusal(setup.off.prefix(1).uppercased() + setup.off.dropFirst() + ".")
        }
        let address = Self.normalized(relay.address)
        guard let relayName = setup.relays.first(where: { URL(string: $0).map(Self.normalized) == address })
        else { throw Refusal("This server does not use the push relay of this app.") }

        let token = try await system.token()
        let key = try await registeredKey(token: token)
        let permit = try await relay.createPermit(key, serverKey: setup.serverKey)
        let old = try permits.permits().first { $0.permit == permit }
        let messageKey = old?.messageKey ?? Curve25519.KeyAgreement.PrivateKey().rawRepresentation
        // Stored before the server learns of it, so that no message comes that cannot be read.
        try permits.save(
            PushPermit(
                permit: permit, serverKey: setup.serverKey, messageKey: messageKey,
                server: server.profile.id, serverName: server.profile.name))
        let publicKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: messageKey).publicKey
        let install = try permits.installID()
        let request = Rafiki_V1_PutPushDeviceRequest.with {
            $0.installID = install
            $0.name = phoneName
            $0.relay = relayName
            $0.permit = permit
            $0.messageKey = publicKey.rawRepresentation
            $0.kinds = setup.kinds.filter {
                switch PushMessage.Kind(rawValue: $0) {
                case .question: true
                case let kind?: Self.choices.contains(kind) && takes(kind)
                case nil: false
                }
            }
            $0.badge = showsNumber
        }
        let answer = try await PushCalls.put(client, request)
        let id = server.profile.id
        if entries[id] != nil { entries[id] = Entry(permit: permit, device: answer.device.id) }
        revokes.removeAll { $0 == permit }
        // Also those of an earlier installation: the keychain outlives a deleted app.
        let used = Set(entries.values.compactMap(\.permit))
        for old in try permits.permits() where !used.contains(old.permit) {
            try permits.delete(old.permit)
        }
    }

    /// The key under which the relay knows this phone and its present token.
    private func registeredKey(token: String) async throws -> String {
        if let key = defaults.string(forKey: Self.phoneKey) {
            do {
                if try await relay.status(key, token: token).tokenCurrent { return key }
                code = nil
                try await relay.changeToken(key, to: token)
                try await relay.confirm(key, code: awaitCode())
                return key
            } catch let error as PushRelayError where error.needsRegistration {
                defaults.removeObject(forKey: Self.phoneKey)
            }
        }
        let key = try await relay.attester.makeKey()
        code = nil
        try await relay.register(key, token: token)
        try await relay.confirm(key, code: awaitCode())
        defaults.set(key, forKey: Self.phoneKey)
        // The relay deleted the permits of the old registration with it.
        revokes = []
        return key
    }

    private func awaitCode() async throws -> String {
        let end = ContinuousClock.now + codeWait
        while ContinuousClock.now < end {
            if let code {
                self.code = nil
                return code
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Refusal("Apple did not deliver the test message of the relay. Try again later.")
    }

    private func revokeRest() async {
        guard let key = defaults.string(forKey: Self.phoneKey) else {
            revokes = []
            return
        }
        for permit in revokes {
            do {
                try await relay.revoke(key, permit: permit)
            } catch let error as PushRelayError {
                // Unreachable is the one answer after which it still has to be done.
                if case .unreachable = error { return }
            } catch {
                return
            }
            revokes.removeAll { $0 == permit }
        }
    }

    /// Runs a call with a client of its own. Returns what went wrong.
    @discardableResult
    private static func withClient<Answer: Sendable>(
        _ server: Server, _ call: (RafikiClient) async throws -> Answer
    ) async -> String? {
        do {
            let client = try RafikiClient(baseURL: server.profile.url, token: server.token, unaryTimeout: 20)
            defer { client.shutdown() }
            _ = try await call(client)
            return nil
        } catch {
            return text(error)
        }
    }

    private static func text(_ error: any Error) -> String {
        if let error = error as? RafikiError, error.kind == .unauthenticated {
            return "Sign in to this server again."
        }
        return error.localizedDescription
    }

    private static func normalized(_ url: URL) -> String {
        var text = url.absoluteString.lowercased()
        while text.hasSuffix("/") { text.removeLast() }
        return text
    }

    // MARK: - What is remembered

    private var entries: [UUID: Entry] {
        get {
            defaults.data(forKey: Self.entriesKey)
                .flatMap { try? JSONDecoder().decode([UUID: Entry].self, from: $0) } ?? [:]
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: Self.entriesKey) }
    }

    /// Permits to be given back, which was not possible yet.
    private var revokes: [String] {
        get { defaults.stringArray(forKey: Self.revokesKey) ?? [] }
        set { defaults.set(newValue, forKey: Self.revokesKey) }
    }
}

private enum PushCalls {
    static func setup(_ client: RafikiClient) async throws -> Rafiki_V1_GetPushSetupResponse {
        try await client.call { await $0.getPushSetup(request: .init()) }
    }

    static func put(
        _ client: RafikiClient, _ request: Rafiki_V1_PutPushDeviceRequest
    ) async throws -> Rafiki_V1_PutPushDeviceResponse {
        try await client.call { await $0.putPushDevice(request: request) }
    }

    static func delete(_ client: RafikiClient, device: String) async throws {
        let _: Rafiki_V1_DeletePushDeviceResponse = try await client.call {
            await $0.deletePushDevice(request: .with { $0.id = device })
        }
    }

    static func test(_ client: RafikiClient, device: String) async throws {
        let _: Rafiki_V1_TestPushResponse = try await client.call {
            await $0.testPush(request: .with { $0.id = device })
        }
    }
}
