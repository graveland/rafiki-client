#if os(iOS)
    import CryptoKit
    import DeviceCheck
    import Foundation
    import RafikiKit

    /// App Attest: a key in the Secure Enclave of which Apple says that this app holds it.
    struct AppAttester: PhoneAttesting {
        private struct Unsupported: LocalizedError {
            var errorDescription: String? {
                "This device cannot prove to the push relay that the app is real."
            }
        }

        func makeKey() async throws -> String {
            guard DCAppAttestService.shared.isSupported else { throw Unsupported() }
            return try await DCAppAttestService.shared.generateKey()
        }

        func attest(_ key: String, hash: Data) async throws -> Data {
            try await Self.checked {
                try await DCAppAttestService.shared.attestKey(key, clientDataHash: hash)
            }
        }

        func sign(_ key: String, hash: Data) async throws -> Data {
            try await Self.checked {
                try await DCAppAttestService.shared.generateAssertion(key, clientDataHash: hash)
            }
        }

        private static func checked(_ call: () async throws -> Data) async throws -> Data {
            do {
                return try await call()
            } catch let error as DCError {
                switch error.code {
                case .invalidKey, .invalidInput: throw PushRelayError.keyLost
                case .serverUnavailable:
                    throw PushRelayError.unreachable("Apple cannot confirm the app at the moment")
                default: throw error
                }
            }
        }
    }

    #if targetEnvironment(simulator)
        /// The simulator has no App Attest. Only a relay that was built for tests accepts this key.
        struct SimulatorAttester: PhoneAttesting {
            private static let store = "simulatorAttestKey"

            func makeKey() async throws -> String {
                let key = P256.Signing.PrivateKey()
                UserDefaults.standard.set(key.rawRepresentation, forKey: Self.store)
                return Data(SHA256.hash(data: key.publicKey.derRepresentation)).base64EncodedString()
            }

            func attest(_ key: String, hash: Data) async throws -> Data {
                try Self.key().publicKey.derRepresentation
            }

            func sign(_ key: String, hash: Data) async throws -> Data {
                try Self.key().signature(for: hash).derRepresentation
            }

            private static func key() throws -> P256.Signing.PrivateKey {
                guard let data = UserDefaults.standard.data(forKey: store) else {
                    throw PushRelayError.keyLost
                }
                return try P256.Signing.PrivateKey(rawRepresentation: data)
            }
        }
    #endif
#endif
