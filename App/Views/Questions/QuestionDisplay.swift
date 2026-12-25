import Foundation
import RafikiSDK

/// Display values the question surfaces share: how a question is identified,
/// who asked it and when it was asked.
enum QuestionDisplay {
    static func key(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func key(of question: Rafiki_V1_Question) -> String? {
        key(question.id)
    }

    static func title(_ question: Rafiki_V1_Question) -> String {
        let trimmed = question.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Question" : question.title
    }

    static func askedByName(_ question: Rafiki_V1_Question) -> String {
        let name = question.askedByName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let child = question.askedBy.trimmingCharacters(in: .whitespacesAndNewlines)
        return child.isEmpty ? "Unknown agent" : child
    }

    static func askerID(_ question: Rafiki_V1_Question) -> String? {
        key(question.askedBy)
    }

    static func isRound(_ question: Rafiki_V1_Question) -> Bool {
        key(question.groupID) != nil
    }

    /// When the question was asked, falling back to its last update.
    static func created(_ question: Rafiki_V1_Question) -> Date? {
        if question.hasCreatedAt {
            let stamp = question.createdAt
            return Date(
                timeIntervalSince1970: TimeInterval(stamp.seconds)
                    + TimeInterval(stamp.nanos) / 1_000_000_000)
        }
        if question.hasUpdatedAt {
            let stamp = question.updatedAt
            return Date(
                timeIntervalSince1970: TimeInterval(stamp.seconds)
                    + TimeInterval(stamp.nanos) / 1_000_000_000)
        }
        return nil
    }
}
