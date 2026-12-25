import Foundation
import Observation
import RafikiSDK

public struct ServerProfile: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var url: URL

    public init(id: UUID = UUID(), name: String, url: URL) {
        self.id = id
        self.name = name
        self.url = url
    }
}

/// Why a server list operation failed before reaching the daemon.
public enum ServerListError: Error, LocalizedError, Equatable, Sendable {
    /// The token is empty or holds a character outside printable ASCII.
    case invalidToken
    /// No server has that id.
    case unknownServer

    public var errorDescription: String? {
        switch self {
        case .invalidToken:
            "a token must be printable ASCII with no spaces"
        case .unknownServer:
            "no server has that id"
        }
    }
}

public enum ServerAddress {
    /// The URL a typed address means. Throws RafikiError(.invalidURL).
    public static func parse(_ text: String, allowsLoopbackHTTP: Bool) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw invalidAddress() }
        let candidate = hasScheme(trimmed) ? trimmed : "https://" + trimmed
        guard var components = URLComponents(string: candidate),
            let host = components.host, !host.isEmpty
        else { throw invalidAddress() }
        guard components.user == nil, components.password == nil else { throw invalidAddress() }
        guard components.query == nil, components.fragment == nil else { throw invalidAddress() }
        components.scheme = components.scheme?.lowercased()
        components.host = host.lowercased()
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        guard let url = components.url else { throw invalidAddress() }
        if url.scheme == "http" && !allowsLoopbackHTTP {
            throw RafikiError(.invalidURL, message: "the address must use https")
        }
        let client = try RafikiClient(baseURL: url, token: nil)
        client.shutdown()
        return url
    }

    private static func hasScheme(_ text: String) -> Bool {
        guard let separator = text.range(of: "://") else { return false }
        let prefix = text[..<separator.lowerBound]
        guard let first = prefix.unicodeScalars.first, first.properties.isAlphabetic else {
            return false
        }
        return prefix.unicodeScalars.allSatisfy { scalar in
            scalar.properties.isAlphabetic || scalar.properties.numericType != nil
                || scalar == "+" || scalar == "-" || scalar == "."
        }
    }

    private static func invalidAddress() -> RafikiError {
        RafikiError(.invalidURL, message: "that is not a server address")
    }
}

/// A destructive server action runs its token or profile change first. Local
/// content (session, cache and drafts) is discarded only after that change
/// succeeds, so a refused token operation leaves everything in place.
public enum ServerDeparture {
    @MainActor public static func perform(
        _ change: @MainActor () throws -> Void,
        then discard: @MainActor () async -> Void
    ) async throws {
        try change()
        await discard()
    }
}

@MainActor @Observable
public final class ServerList {
    public private(set) var servers: [ServerProfile]
    public private(set) var activeID: UUID?

    public var active: ServerProfile? {
        guard let activeID else { return nil }
        return servers.first { $0.id == activeID }
    }

    private let defaults: UserDefaults
    private let tokens: any TokenStore

    private static let serversKey = "servers"
    private static let activeKey = "activeServer"

    public init(defaults: UserDefaults, tokens: any TokenStore) {
        self.defaults = defaults
        self.tokens = tokens
        let stored = Self.loadServers(from: defaults)
        servers = stored
        activeID = Self.loadActive(from: defaults).flatMap { id in
            stored.contains { $0.id == id } ? id : nil
        }
    }

    /// Adds a server and makes it active. No profile is kept if the token
    /// cannot be stored.
    @discardableResult
    public func add(name: String, url: URL, token: String) throws -> ServerProfile {
        let cleanToken = try TokenText.normalized(token)
        let profile = ServerProfile(name: name, url: url)
        try tokens.setToken(cleanToken, for: profile.id)
        servers.append(profile)
        activeID = profile.id
        save()
        return profile
    }

    /// Changes a server's name and address. Moving it to another scheme, host
    /// or port drops its token, because the token belonged to the old server.
    public func update(_ id: UUID, name: String, url: URL) throws {
        guard let index = servers.firstIndex(where: { $0.id == id }) else {
            throw ServerListError.unknownServer
        }
        let moved = Self.endpoint(of: servers[index].url) != Self.endpoint(of: url)
        if moved {
            try tokens.deleteToken(for: id)
        }
        servers[index].name = name
        servers[index].url = url
        save()
    }

    public func setToken(_ token: String, for id: UUID) throws {
        let cleanToken = try TokenText.normalized(token)
        guard servers.contains(where: { $0.id == id }) else {
            throw ServerListError.unknownServer
        }
        try tokens.setToken(cleanToken, for: id)
    }

    public func token(for id: UUID) throws -> String? {
        try tokens.token(for: id)
    }

    /// Deletes the server's token and keeps its profile.
    public func signOut(_ id: UUID) throws {
        guard servers.contains(where: { $0.id == id }) else {
            throw ServerListError.unknownServer
        }
        try tokens.deleteToken(for: id)
    }

    /// Deletes the token, then the profile. A refused token delete keeps the
    /// server.
    public func remove(_ id: UUID) throws {
        guard let index = servers.firstIndex(where: { $0.id == id }) else {
            throw ServerListError.unknownServer
        }
        try tokens.deleteToken(for: id)
        servers.remove(at: index)
        if activeID == id {
            activeID = servers.first?.id
        }
        save()
    }

    public func activate(_ id: UUID) {
        guard servers.contains(where: { $0.id == id }) else { return }
        activeID = id
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(servers) {
            defaults.set(data, forKey: Self.serversKey)
        }
        if let activeID, let data = try? JSONEncoder().encode(activeID) {
            defaults.set(data, forKey: Self.activeKey)
        } else {
            defaults.removeObject(forKey: Self.activeKey)
        }
    }

    private static func loadServers(from defaults: UserDefaults) -> [ServerProfile] {
        guard let data = defaults.data(forKey: serversKey) else { return [] }
        return (try? JSONDecoder().decode([ServerProfile].self, from: data)) ?? []
    }

    private static func loadActive(from defaults: UserDefaults) -> UUID? {
        guard let data = defaults.data(forKey: activeKey) else { return nil }
        return try? JSONDecoder().decode(UUID.self, from: data)
    }

    private struct Endpoint: Equatable {
        let scheme: String?
        let host: String?
        let port: Int?
    }

    private static func endpoint(of url: URL) -> Endpoint {
        let scheme = url.scheme?.lowercased()
        let port: Int?
        if let explicit = url.port {
            port = explicit
        } else if scheme == "https" {
            port = 443
        } else if scheme == "http" {
            port = 80
        } else {
            port = nil
        }
        return Endpoint(scheme: scheme, host: url.host()?.lowercased(), port: port)
    }
}
