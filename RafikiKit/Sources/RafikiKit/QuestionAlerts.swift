import Foundation
import RafikiSDK

/// What a click on a question alert opens: the question while the store still
/// holds it, or a note that it is gone.
public enum QuestionOpenResult: Equatable, Sendable {
    case open(String)
    case gone
}

/// The actions a question raises take: which question a popup opens, which
/// questions post notifications, and which notifications to withdraw.
public struct QuestionAlertPlan: Equatable, Sendable {
    /// The question whose id the popup opens, when the popup is on and nothing
    /// is on screen.
    public let popupID: String?
    /// The questions to post notifications for, oldest first.
    public let post: [Rafiki_V1_Question]
    /// Notification identifiers to withdraw.
    public let withdraw: [String]

    public init(popupID: String?, post: [Rafiki_V1_Question], withdraw: [String]) {
        self.popupID = popupID
        self.post = post
        self.withdraw = withdraw
    }
}

/// The wording and checks the question alerts share.
public enum QuestionAlerts {
    /// What is said when a clicked notification names a question the store no
    /// longer holds.
    public static let goneMessage = "That question is no longer open."

    /// The id a question is known by, trimmed, or nil when blank.
    public static func normalizedID(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether the store still holds the clicked question.
    public static func openResult(
        for clickedID: String,
        in questions: [Rafiki_V1_Question]
    ) -> QuestionOpenResult {
        guard let id = normalizedID(clickedID),
            questions.contains(where: { normalizedID($0.id) == id })
        else {
            return .gone
        }
        return .open(id)
    }
}

/// Tracks the notifications that were posted and plans what a fresh question
/// or a store change does. A question on screen is neither popped up again nor
/// posted, and a question that leaves the store has its notification withdrawn.
public struct QuestionAlertPlanner: Sendable {
    public private(set) var posted: Set<String>

    public init(posted: Set<String> = []) {
        self.posted = posted
    }

    /// Plans one store change. `fresh` are the questions that just became the
    /// operator's to answer, oldest first. `onScreenID` is the question a
    /// surface currently shows. A question that the popup opens counts as on
    /// screen, so it is not also posted.
    public mutating func plan(
        fresh: [Rafiki_V1_Question],
        current: [Rafiki_V1_Question],
        onScreenID: String?,
        notifications: Bool,
        popup: Bool
    ) -> QuestionAlertPlan {
        let currentIDs = Set(current.compactMap { QuestionAlerts.normalizedID($0.id) })
        let withdrawn = posted.subtracting(currentIDs).sorted()
        posted = posted.intersection(currentIDs)

        let onScreen = onScreenID.flatMap(QuestionAlerts.normalizedID)
        var popupID: String?
        if popup, onScreen == nil {
            popupID = fresh.first.flatMap { QuestionAlerts.normalizedID($0.id) }
        }
        let effectiveOnScreen = onScreen ?? popupID

        var toPost: [Rafiki_V1_Question] = []
        if notifications {
            for question in fresh {
                guard let id = QuestionAlerts.normalizedID(question.id),
                    id != effectiveOnScreen
                else { continue }
                toPost.append(question)
                posted.insert(id)
            }
        }
        return QuestionAlertPlan(popupID: popupID, post: toPost, withdraw: withdrawn)
    }

    /// Forgets one id, for a click on a notification whose question is gone.
    public mutating func forget(_ id: String) {
        guard let clean = QuestionAlerts.normalizedID(id) else { return }
        posted.remove(clean)
    }

    /// Forgets every posted id and returns them so their notifications can be
    /// withdrawn when the session closes.
    public mutating func forgetAll() -> [String] {
        let ids = posted.sorted()
        posted.removeAll()
        return ids
    }
}
