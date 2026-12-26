import Foundation
import RafikiSDK

/// A message on its way: it is drawn after the transcript until the transcript
/// shows it, or until the operator does something about its failure.
public struct OutgoingMessage: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case sending
        /// The daemon has it and the agent has not taken it yet.
        case sent(at: Date)
        case failed(String)
    }

    public let id: UUID
    public let text: String
    public let images: [ImageAttachment]
    public internal(set) var state: State
    let action: Composer.Action
    /// The last row of the transcript when it was sent. Its own row comes later.
    var after: String?
}

/// The part of a transcript row that says which outgoing message it is.
public struct DeliveredRow: Equatable, Sendable {
    public let id: String
    public let isUser: Bool
    public let text: String
    public let hasImages: Bool

    public init(id: String, isUser: Bool, text: String, hasImages: Bool) {
        self.id = id
        self.isUser = isUser
        self.text = text
        self.hasImages = hasImages
    }
}

/// Matches outgoing messages with the rows they became. The daemon names the
/// row only for some agents, so the text decides.
struct OutgoingMatcher {
    /// Rows that already accounted for a message, so that the same text sent
    /// twice needs two rows.
    private var claimed: Set<String> = []

    /// The messages that no row in `rows` accounts for.
    mutating func undelivered(
        _ outgoing: [OutgoingMessage], in rows: [DeliveredRow]
    ) -> [OutgoingMessage] {
        outgoing.filter { message in
            let later = Self.rows(after: message.after, in: rows).filter(\.isUser)
            let text = Self.trimmed(message.text)
            if text.isEmpty {
                guard
                    let row = later.first(where: { $0.hasImages && !claimed.contains($0.id) })
                else { return true }
                claimed.insert(row.id)
                return false
            }
            if let row = later.first(where: {
                !claimed.contains($0.id) && Self.trimmed($0.text) == text
            }) {
                claimed.insert(row.id)
                return false
            }
            // An agent that was busy can get several messages as one. A failed message is not
            // among them, and must not vanish because a longer one repeats its words.
            guard case .sent = message.state else { return true }
            return !later.contains { !claimed.contains($0.id) && $0.text.contains(text) }
        }
    }

    /// A refreshed transcript may have lost the row, and then only its end can be new.
    private static func rows(after id: String?, in rows: [DeliveredRow]) -> ArraySlice<DeliveredRow> {
        guard let id else { return rows[...] }
        guard let index = rows.lastIndex(where: { $0.id == id }) else { return rows.suffix(10) }
        return rows[(index + 1)...]
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
