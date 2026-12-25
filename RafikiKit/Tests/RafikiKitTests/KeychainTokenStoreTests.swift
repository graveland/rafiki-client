import Foundation
import Testing

@testable import RafikiKit

#if os(macOS)
    /// Uses this Mac's login keychain, under a random server id that is removed again.
    @Suite struct KeychainTokenStoreTests {
        @Test func aTokenIsStoredReplacedAndDeleted() throws {
            let store = KeychainTokenStore()
            let server = UUID()
            defer { try? store.deleteToken(for: server) }

            #expect(try store.token(for: server) == nil)
            try store.setToken("first", for: server)
            #expect(try store.token(for: server) == "first")
            try store.setToken("second", for: server)
            #expect(try store.token(for: server) == "second")
            #expect(try store.token(for: UUID()) == nil)
            try store.deleteToken(for: server)
            #expect(try store.token(for: server) == nil)
            try store.deleteToken(for: server)
        }
    }
#endif
