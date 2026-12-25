import Foundation
import RafikiSDK

/// The questions the menu bar item and its commands offer.
public enum QuestionMenu {
    /// How many questions the menu bar item lists.
    public static let limit = 5

    /// The oldest questions awaiting the operator's answer, at most `limit`.
    public static func awaitingQuestions(
        _ questions: [Rafiki_V1_Question]
    ) -> [Rafiki_V1_Question] {
        Array(
            questions
                .filter(\.awaitingOperator)
                .sorted(by: QuestionVisibility.ordered)
                .prefix(limit))
    }

    /// The next question to show: the next question awaiting the operator
    /// after `current`, wrapping to the oldest, or the oldest when `current`
    /// names no awaited question. Nil when nothing awaits the operator or when
    /// `current` is the only one.
    public static func next(
        after current: String?,
        in questions: [Rafiki_V1_Question]
    ) -> Rafiki_V1_Question? {
        let awaiting =
            questions
            .filter(\.awaitingOperator)
            .sorted(by: QuestionVisibility.ordered)
        guard !awaiting.isEmpty else { return nil }
        if let current, let key = QuestionAlerts.normalizedID(current),
            let index = awaiting.firstIndex(where: {
                QuestionAlerts.normalizedID($0.id) == key
            })
        {
            guard awaiting.count > 1 else { return nil }
            let next = awaiting.index(after: index)
            return next < awaiting.endIndex ? awaiting[next] : awaiting[awaiting.startIndex]
        }
        return awaiting.first
    }
}
