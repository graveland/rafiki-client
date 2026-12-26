import Foundation
import RafikiSDK

/// Which questions a sheet pages through, which page follows an action and how
/// the queue lists open questions. Pure functions over the questions and
/// drafts, so the views carry none of these decisions.
public enum QuestionPages {
    /// The questions `asker` asked, or all of them when it is nil.
    public static func asked(
        by asker: String?, in questions: [Rafiki_V1_Question]
    ) -> [Rafiki_V1_Question] {
        guard let asker else { return questions }
        return questions.filter { $0.askedBy == asker }
    }

    /// The questions `asker` waits on the operator to answer, oldest first.
    public static func awaiting(
        from asker: String, in questions: [Rafiki_V1_Question]
    ) -> [Rafiki_V1_Question] {
        asked(by: asker, in: questions)
            .filter(\.awaitingOperator)
            .sorted(by: QuestionVisibility.ordered)
    }

    /// The group that anchors the pages for `start`: the group remembered from
    /// an earlier read, else the group of the start question when the store
    /// lists it. Nil when the start question is ungrouped or absent.
    public static func anchorGroup(
        forStart start: String,
        in questions: [Rafiki_V1_Question],
        remembered: String?
    ) -> String? {
        if let remembered, let group = QuestionIdentity.id(remembered) { return group }
        guard let key = QuestionIdentity.id(start),
            let question = questions.first(where: { QuestionIdentity.id(of: $0) == key })
        else { return nil }
        return QuestionIdentity.id(question.groupID)
    }

    /// The pages of a sheet opened on `start`: the round of the anchor group,
    /// or the start question alone when it has no group, then every other
    /// question awaiting the operator. The current question stays while the
    /// store holds it, whatever its turn, so a reply that hands the turn back
    /// does not take the page away. Oldest first within each part.
    public static func pages(
        forStart start: String,
        in questions: [Rafiki_V1_Question],
        rememberedGroup: String?,
        current: String
    ) -> [Rafiki_V1_Question] {
        let ordered = questions.sorted(by: QuestionVisibility.ordered)
        let startKey = QuestionIdentity.id(start)
        let currentKey = QuestionIdentity.id(current)
        if let group = anchorGroup(forStart: start, in: ordered, remembered: rememberedGroup) {
            let round = ordered.filter { QuestionIdentity.id($0.groupID) == group }
            let roundKeys = Set(round.compactMap { QuestionIdentity.id(of: $0) })
            let others = ordered.filter { question in
                guard let key = QuestionIdentity.id(of: question), !roundKeys.contains(key)
                else { return false }
                return question.awaitingOperator || key == currentKey
            }
            return round + others
        }
        if let startKey,
            let startQuestion = ordered.first(where: { QuestionIdentity.id(of: $0) == startKey })
        {
            let others = ordered.filter { question in
                guard let key = QuestionIdentity.id(of: question), key != startKey
                else { return false }
                return question.awaitingOperator || key == currentKey
            }
            return [startQuestion] + others
        }
        let candidates = ordered.filter { question in
            guard let key = QuestionIdentity.id(of: question) else { return false }
            return question.awaitingOperator || key == currentKey
        }
        return candidates.isEmpty ? ordered : candidates
    }

    /// Whether the page `current` was closed elsewhere: the store no longer
    /// lists the question, and the store is authoritative about the rest (live)
    /// or holds other questions, so an empty store still loading is not a
    /// closure.
    public static func closedElsewhere(
        current: String,
        in questions: [Rafiki_V1_Question],
        wasShown: Bool,
        isLive: Bool
    ) -> Bool {
        guard wasShown, let key = QuestionIdentity.id(current) else { return false }
        if questions.contains(where: { QuestionIdentity.id(of: $0) == key }) { return false }
        return isLive || !questions.isEmpty
    }

    /// The id of the page the sheet lands on after acting on `acted`: the next
    /// operator-turn page strictly after it in `before` when that page is still
    /// listed in `after`, else the first page in `after` awaiting the operator
    /// other than `acted`, else nil when no page follows.
    public static func landing(
        after acted: String,
        before: [Rafiki_V1_Question],
        after: [Rafiki_V1_Question]
    ) -> String? {
        let actedKey = QuestionIdentity.id(acted)
        if let actedKey,
            let next = QuestionAnswerForm.nextOperatorTurn(after: actedKey, in: before),
            let nextKey = QuestionIdentity.id(of: next),
            after.contains(where: { QuestionIdentity.id(of: $0) == nextKey })
        {
            return nextKey
        }
        return
            after
            .first { question in
                guard let key = QuestionIdentity.id(of: question) else { return false }
                return question.awaitingOperator && key != actedKey
            }
            .flatMap { QuestionIdentity.id(of: $0) }
    }

    /// What a sheet does when the question it shows is answered or withdrawn elsewhere.
    public enum Departure: Equatable, Sendable {
        /// The page stays, because it holds text the operator typed.
        case stay
        case show(String)
        /// Nothing else waits for the operator.
        case close
    }

    public static func departure(
        of closed: String,
        before: [Rafiki_V1_Question],
        after: [Rafiki_V1_Question],
        hasTypedText: Bool
    ) -> Departure {
        if hasTypedText { return .stay }
        return landing(after: closed, before: before, after: after).map(Departure.show) ?? .close
    }

    /// The id of the page offered after a page closed elsewhere: the first page
    /// awaiting the operator, else the first page still listed.
    public static func nextAfterClosed(
        _ closed: String,
        in pages: [Rafiki_V1_Question]
    ) -> String? {
        if let next = QuestionAnswerForm.nextOperatorTurn(after: closed, in: pages),
            let key = QuestionIdentity.id(of: next)
        {
            return key
        }
        return pages.first.flatMap { QuestionIdentity.id(of: $0) }
    }

    /// The queue's row order: the operator's turn first, then the rest, oldest
    /// first inside each part.
    public static func queueOrder(_ questions: [Rafiki_V1_Question]) -> [Rafiki_V1_Question] {
        let ordered = questions.sorted(by: QuestionVisibility.ordered)
        return ordered.filter(\.awaitingOperator)
            + ordered.filter { !$0.awaitingOperator }
    }
}

/// Whether a round's one-press accept may be offered, and what makes a member
/// draft touched.
public enum QuestionRoundAcceptance {
    /// Whether the draft holds a pick other than the recommended one, a
    /// non-blank comment or Other text.
    public static func isTouched(
        _ draft: QuestionDraft,
        for question: Rafiki_V1_Question
    ) -> Bool {
        let recommended = QuestionAnswerForm.initialSelection(
            options: question.options,
            recommended: QuestionIdentity.id(question.recommended)
        )
        if draft.selection != recommended { return true }
        if QuestionTypedText.hasText(draft.comment) { return true }
        if QuestionTypedText.hasText(draft.otherText) { return true }
        return false
    }

    /// Whether every member of the round can be accepted with its
    /// recommendation and no member's draft is touched.
    public static func canAcceptRecommended(
        _ round: [Rafiki_V1_Question],
        drafts: [String: QuestionDraft]
    ) -> Bool {
        guard QuestionVisibility.canAcceptRecommended(round) else { return false }
        return round.allSatisfy { question in
            guard let key = QuestionIdentity.id(of: question), let draft = drafts[key] else {
                return true
            }
            return !isTouched(draft, for: question)
        }
    }

    /// Whether the sheet offers one-press accept for `round`: the round is
    /// group-scoped, every member can be accepted with its recommendation and
    /// no member's draft is touched.
    public static func canOfferAccept(
        _ round: [Rafiki_V1_Question],
        drafts: [String: QuestionDraft]
    ) -> Bool {
        guard let first = round.first, QuestionIdentity.id(first.groupID) != nil else {
            return false
        }
        return canAcceptRecommended(round, drafts: drafts)
    }
}

/// The typed text the sheet keeps in its drafts and replies.
public enum QuestionTypedText {
    /// The confirmation shown before typed comments and replies are discarded.
    public static let discardTitle = "Discard typed text?"
    public static let discardMessage = "Your typed comments and replies will be discarded."

    public static func hasText(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether any draft comment or Other text, or any reply, holds typed text.
    public static func hasAny(
        drafts: [String: QuestionDraft],
        replies: [String: String]
    ) -> Bool {
        if drafts.values.contains(where: { hasText($0.comment) || hasText($0.otherText) }) {
            return true
        }
        return replies.values.contains(where: { hasText($0) })
    }

    /// The typed text held for one question: its comment, its Other text and
    /// its reply, in that order, with blank strings left out.
    public static func parts(
        drafts: [String: QuestionDraft],
        replies: [String: String],
        question: String
    ) -> [String] {
        guard let key = QuestionIdentity.id(question) else { return [] }
        var parts: [String] = []
        if let comment = drafts[key]?.comment, hasText(comment) { parts.append(comment) }
        if let other = drafts[key]?.otherText, hasText(other) { parts.append(other) }
        if let reply = replies[key], hasText(reply) { parts.append(reply) }
        return parts
    }
}

extension QuestionDraft {
    /// Blanks the text a successful answer sent, which is all of it.
    public mutating func clearSentAnswer() {
        comment = ""
        otherText = ""
    }
}

extension QuestionRoundAccept {
    /// The accept for a round at each member's draft revision when the sheet
    /// holds a draft for it, else at the member's own revision.
    public static func draftAccept(
        round: [Rafiki_V1_Question],
        drafts: [String: QuestionDraft]
    ) -> QuestionRoundAccept? {
        var revisions: [String: Int64] = [:]
        for question in round {
            guard let key = QuestionIdentity.id(of: question) else { continue }
            revisions[key] = drafts[key]?.rev ?? question.rev
        }
        return QuestionRoundAccept(round: round, revisions: revisions)
    }
}
