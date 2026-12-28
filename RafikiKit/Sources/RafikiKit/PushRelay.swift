import CryptoKit
import Foundation

/// Proves to the relay that the real app on a real phone is asking. On a phone this is App Attest.
public protocol PhoneAttesting: Sendable {
    /// Makes a key that never leaves the phone and returns its identifier.
    func makeKey() async throws -> String
    /// Apple's statement that `key` belongs to this app, over a hash.
    func attest(_ key: String, hash: Data) async throws -> Data
    /// A signature with `key` over a hash. `PushRelayError.keyLost` when the phone has no such key.
    func sign(_ key: String, hash: Data) async throws -> Data
}

public enum PushRelayError: Error, LocalizedError, Equatable, Sendable {
    /// The key is of an earlier installation or of another phone.
    case keyLost
    /// The relay said no.
    case refused(code: String, message: String)
    case unreachable(String)

    public var errorDescription: String? {
        switch self {
        case .keyLost: "This phone has to be registered again."
        case .refused(_, let message): message.isEmpty ? "The push relay refused." : message
        case .unreachable(let reason): "The push relay cannot be reached: \(reason)"
        }
    }

    /// Whether the relay does not know this phone, so that it has to register from the start.
    var needsRegistration: Bool {
        if case .refused(let code, _) = self { return code == "device_unknown" }
        return self == .keyLost
    }
}

/// The calls of a phone to the relay, as github.com/graveland/rafiki-relay describes them in
/// PROTOCOL.md. One call at a time: the counter in the phone's signatures has to rise.
struct PushRelay: Sendable {
    let address: URL
    let attester: any PhoneAttesting
    let session: URLSession

    struct Status: Decodable, Sendable {
        struct Permit: Decodable, Sendable {
            let permit: String
            let serverKey: Data
            private enum CodingKeys: String, CodingKey {
                case permit
                case serverKey = "server_key"
            }
        }
        let tokenCurrent: Bool
        let permits: [Permit]
        private enum CodingKeys: String, CodingKey {
            case permits
            case tokenCurrent = "token_current"
        }
    }

    private struct Nothing: Decodable {}
    private struct Challenge: Decodable { let challenge: String }
    private struct Permit: Decodable { let permit: String }
    private struct Refusal: Decodable {
        let error: String
        let message: String
    }
    private struct Envelope: Encodable {
        let keyID: Data
        let data: Data
        let proof: Data
        private enum CodingKeys: String, CodingKey {
            case data, proof
            case keyID = "key_id"
        }
    }

    /// Registers `key`, or changes its token. The relay sends a code to the token, for `confirm`.
    func register(_ key: String, token: String) async throws {
        let _: Nothing = try await call("devices/register", "register", key, ["token": token], attests: true)
    }

    func changeToken(_ key: String, to token: String) async throws {
        let _: Nothing = try await call("devices/token", "token", key, ["token": token])
    }

    func confirm(_ key: String, code: String) async throws {
        let _: Nothing = try await call("devices/confirm", "confirm", key, ["code": code])
    }

    func status(_ key: String, token: String) async throws -> Status {
        try await call("devices/status", "status", key, ["token": token])
    }

    func createPermit(_ key: String, serverKey: Data) async throws -> String {
        let answer: Permit = try await call(
            "permits/create", "permit", key, ["server_key": serverKey.base64EncodedString()])
        return answer.permit
    }

    func revoke(_ key: String, permit: String) async throws {
        let _: Nothing = try await call("permits/revoke", "revoke", key, ["permit": permit])
    }

    private func call<Answer: Decodable>(
        _ path: String, _ name: String, _ key: String, _ fields: [String: String], attests: Bool = false
    ) async throws -> Answer {
        guard let keyID = Data(base64Encoded: key) else { throw PushRelayError.keyLost }
        let challenge: Challenge = try await send(URLRequest(url: url("challenge")))
        var fields = fields
        fields["call"] = name
        fields["challenge"] = challenge.challenge
        let data = try JSONEncoder().encode(fields)
        let hash = Data(SHA256.hash(data: data))
        let proof =
            attests
            ? try await attester.attest(key, hash: hash) : try await attester.sign(key, hash: hash)
        var request = URLRequest(url: url(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Envelope(keyID: keyID, data: data, proof: proof))
        return try await send(request)
    }

    private func url(_ path: String) -> URL { address.appending(path: "v1/\(path)") }

    private func send<Answer: Decodable>(_ request: URLRequest) async throws -> Answer {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code != .cancelled {
            throw PushRelayError.unreachable(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            if let refusal = try? JSONDecoder().decode(Refusal.self, from: data) {
                throw PushRelayError.refused(code: refusal.error, message: refusal.message)
            }
            throw PushRelayError.unreachable("it answered \(status)")
        }
        return try JSONDecoder().decode(Answer.self, from: data)
    }
}
