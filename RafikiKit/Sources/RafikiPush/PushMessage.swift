import CryptoKit
import Foundation

/// The text of a push, as `Message` in rafiki's `pkg/push/message.go` defines it. The two change
/// together. Unknown fields are ignored, so a newer server can send more.
public struct PushMessage: Decodable, Equatable, Sendable {
    /// What a push is about. A kind this version does not know shows its title and body.
    public enum Kind: String, Sendable {
        case question
        /// Something an agent tells, which needs no answer.
        case notice
        /// A change of a standing instruction that waits for approval. `title` is the name of the
        /// memory, and `body` its new text, which is empty when it is to be deleted.
        case memory
        /// An agent failed or used up its budget.
        case trouble
        /// What an agent recorded when it finished.
        case result
        case test
        /// Shows nothing: `closed` no longer wait.
        case closed
    }

    public let time: Int64
    public let kindName: String
    public let title: String
    public let body: String
    public let agent: String
    public let agentID: String
    /// The record to open.
    public let id: String
    /// More records of the same agent that the notification stands for.
    public let also: [String]
    /// The records whose notifications should go away.
    public let closed: [String]

    public var kind: Kind? { Kind(rawValue: kindName) }

    private enum CodingKeys: String, CodingKey {
        case time, title, body, agent, id, also, closed
        case kindName = "kind"
        case agentID = "agent_id"
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func text(_ key: CodingKeys) throws -> String {
            try values.decodeIfPresent(String.self, forKey: key) ?? ""
        }
        time = try values.decodeIfPresent(Int64.self, forKey: .time) ?? 0
        kindName = try text(.kindName)
        title = try text(.title)
        body = try text(.body)
        agent = try text(.agent)
        agentID = try text(.agentID)
        id = try text(.id)
        also = try values.decodeIfPresent([String].self, forKey: .also) ?? []
        closed = try values.decodeIfPresent([String].self, forKey: .closed) ?? []
    }

    public enum Problem: Error { case malformed, notFromServer }

    /// Opens what the server of `permit` sealed for this phone.
    public static func open(_ sealed: Data, for permit: PushPermit) throws -> PushMessage {
        let keySize = 32
        let signatureSize = 64
        let sealed = Data(sealed)
        guard sealed.count > keySize else { throw Problem.malformed }
        var recipient = try HPKE.Recipient(
            privateKey: Curve25519.KeyAgreement.PrivateKey(rawRepresentation: permit.messageKey),
            ciphersuite: .Curve25519_SHA256_ChachaPoly,
            info: Data("rafiki push v1\n\(permit.permit)".utf8),
            encapsulatedKey: Data(sealed.prefix(keySize)))
        let plain = Data(try recipient.open(Data(sealed.dropFirst(keySize))))
        guard plain.count >= signatureSize + 2 else { throw Problem.malformed }
        let size = Int(plain[signatureSize]) << 8 | Int(plain[signatureSize + 1])
        let start = signatureSize + 2
        guard size <= plain.count - start else { throw Problem.malformed }
        let json = Data(plain[start..<start + size])
        let signed = Data("rafiki push message v1\n\(permit.permit)\n".utf8) + json
        let server = try Curve25519.Signing.PublicKey(rawRepresentation: permit.serverKey)
        guard server.isValidSignature(Data(plain.prefix(signatureSize)), for: signed) else {
            throw Problem.notFromServer
        }
        return try JSONDecoder().decode(PushMessage.self, from: json)
    }
}

/// What a notification shows.
public struct PushText: Equatable, Sendable {
    public let title: String
    public let subtitle: String
    public let body: String

    /// `server` is named when the phone hears from more than one.
    public init(_ message: PushMessage, server: String?) {
        let agent = message.agent.isEmpty ? "Rafiki" : message.agent
        title = server.map { "\(agent) · \($0)" } ?? agent
        var lines = [Self.plain(message.body)]
        let isProposal = message.kind == .memory
        if isProposal {
            subtitle = "Wants to \(message.body.isEmpty ? "delete" : "change") an instruction"
            lines.insert(message.title, at: 0)
        } else {
            subtitle = message.title
        }
        let thing = isProposal ? "proposal" : "question"
        switch message.also.count {
        case 0: break
        case 1: lines.append("And one more \(thing).")
        default: lines.append("And \(message.also.count) more \(thing)s.")
        }
        body = lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Markdown without its marks, because a notification shows them as they are.
    public static func plain(_ markdown: String) -> String {
        markdown.split(separator: "\n").compactMap { line -> String? in
            var line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { return nil }
            if line.hasPrefix("#") {
                line = line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
            }
            for mark in ["- ", "* "] where line.hasPrefix(mark) { line = "• " + line.dropFirst(2) }
            let options = AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace)
            let text = (try? AttributedString(markdown: line, options: options))
                .map { String($0.characters) }
            let result = text ?? line
            return result.isEmpty ? nil : result
        }
        .joined(separator: "\n")
    }
}
