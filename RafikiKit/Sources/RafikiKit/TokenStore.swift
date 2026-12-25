import Foundation
import Security
import Synchronization

public protocol TokenStore: Sendable {
    func token(for server: UUID) throws -> String?
    func setToken(_ token: String, for server: UUID) throws
    func deleteToken(for server: UUID) throws
}

/// Trims ASCII whitespace at the ends and accepts only bytes 0x21...0x7E.
enum TokenText {
    private static let edgeWhitespace = CharacterSet(
        charactersIn: "\u{09}\u{0A}\u{0B}\u{0C}\u{0D} ")

    static func normalized(_ token: String) throws -> String {
        let trimmed = token.trimmingCharacters(in: Self.edgeWhitespace)
        guard !trimmed.isEmpty else { throw ServerListError.invalidToken }
        guard trimmed.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }) else {
            throw ServerListError.invalidToken
        }
        return trimmed
    }
}

/// A keychain error that names its status and never the stored token.
public struct KeychainError: Error, LocalizedError, Equatable, Sendable {
    public let status: OSStatus

    public init(status: OSStatus) {
        self.status = status
    }

    public var errorDescription: String? {
        "the keychain refused with status \(status)"
    }
}

public struct KeychainTokenStore: TokenStore {
    private static let service = "dev.graveland.Rafiki.token"

    public init() {}

    public func token(for server: UUID) throws -> String? {
        var query = Self.query(for: server)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
        guard let data = result as? Data, let token = String(data: data, encoding: .utf8) else {
            throw KeychainError(status: errSecDecode)
        }
        return token
    }

    public func setToken(_ token: String, for server: UUID) throws {
        let data = Data(token.utf8)
        let update = SecItemUpdate(
            Self.query(for: server) as CFDictionary,
            [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }
        var item = Self.query(for: server)
        item[kSecValueData as String] = data
        #if !os(macOS)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        #endif
        let add = SecItemAdd(item as CFDictionary, nil)
        guard add == errSecSuccess else { throw KeychainError(status: add) }
    }

    public func deleteToken(for server: UUID) throws {
        let status = SecItemDelete(Self.query(for: server) as CFDictionary)
        if status == errSecSuccess || status == errSecItemNotFound { return }
        throw KeychainError(status: status)
    }

    private static func query(for server: UUID) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: server.uuidString,
        ]
        // On macOS this is the login keychain. The data protection keychain refuses an app
        // without a keychain access group (errSecMissingEntitlement), and that entitlement
        // needs a provisioning profile, so a locally signed build could not save a server.
        #if !os(macOS)
            query[kSecAttrSynchronizable as String] = false
            query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }
}

/// Keeps tokens in memory for tests and previews.
public final class MemoryTokenStore: TokenStore {
    private let tokens = Mutex<[UUID: String]>([:])

    public init() {}

    public func token(for server: UUID) throws -> String? {
        tokens.withLock { $0[server] }
    }

    public func setToken(_ token: String, for server: UUID) throws {
        tokens.withLock { $0[server] = token }
    }

    public func deleteToken(for server: UUID) throws {
        tokens.withLock { _ = $0.removeValue(forKey: server) }
    }
}
