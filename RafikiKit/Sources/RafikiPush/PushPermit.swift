import Foundation
import Security

/// The permission of one server to push to this phone, with what is needed to read its messages.
public struct PushPermit: Codable, Equatable, Sendable {
    /// The name the relay gave it, which each push carries.
    public let permit: String
    /// Ed25519, public: whose messages these are.
    public let serverKey: Data
    /// X25519, private: what they are encrypted for.
    public let messageKey: Data
    /// The entry in the server list that a notification opens, and its name there.
    public var server: UUID
    public var serverName: String

    public init(permit: String, serverKey: Data, messageKey: Data, server: UUID, serverName: String) {
        self.permit = permit
        self.serverKey = serverKey
        self.messageKey = messageKey
        self.server = server
        self.serverName = serverName
    }
}

/// Where permits are kept, for the app and for the extension that opens messages.
public protocol PushPermitStore: Sendable {
    func permits() throws -> [PushPermit]
    func save(_ permit: PushPermit) throws
    func delete(_ permit: String) throws
    /// The name of this phone for servers. It outlives the app, so that a phone on which the app
    /// was installed again takes the place it had.
    func installID() throws -> String
}

/// Permits in the keychain group that the app shares with its notification extension. They can be
/// read while the phone is locked, once it was unlocked after a start, and never leave the phone.
public struct KeychainPushPermits: PushPermitStore {
    public struct Failure: Error, LocalizedError {
        public let status: OSStatus
        public var errorDescription: String? { "the keychain refused with status \(status)" }
    }

    private static let service = "dev.graveland.rafiki.push"
    private static let installService = "dev.graveland.rafiki.install"
    private let group: String

    /// The group is named in the Info.plist of both, because its prefix depends on who signs.
    public init(bundle: Bundle = .main) {
        group = bundle.object(forInfoDictionaryKey: "PushKeychainGroup") as? String ?? ""
    }

    public func permits() throws -> [PushPermit] {
        var query = query(nil)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess else { throw Failure(status: status) }
        return (result as? [Data] ?? []).compactMap { try? JSONDecoder().decode(PushPermit.self, from: $0) }
    }

    public func save(_ permit: PushPermit) throws {
        try write(JSONEncoder().encode(permit), to: query(permit.permit))
    }

    public func installID() throws -> String {
        let place = query("install", service: Self.installService)
        var read = place
        read[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            return String(decoding: data, as: UTF8.self)
        }
        guard status == errSecItemNotFound else { throw Failure(status: status) }
        let id = UUID().uuidString
        try write(Data(id.utf8), to: place)
        return id
    }

    private func write(_ data: Data, to place: [String: Any]) throws {
        let update = SecItemUpdate(
            place as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw Failure(status: update) }
        var item = place
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let add = SecItemAdd(item as CFDictionary, nil)
        guard add == errSecSuccess else { throw Failure(status: add) }
    }

    public func delete(_ permit: String) throws {
        let status = SecItemDelete(query(permit) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }

    private func query(_ account: String?, service: String = service) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if !group.isEmpty { query[kSecAttrAccessGroup as String] = group }
        if let account { query[kSecAttrAccount as String] = account }
        return query
    }
}
