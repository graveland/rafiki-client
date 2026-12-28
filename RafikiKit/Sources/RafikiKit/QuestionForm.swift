import CoreGraphics
import Foundation
import RafikiSDK
import SwiftProtobuf

extension Rafiki_V1_Question {
    /// Whether the question is the operator's to answer. A final question
    /// carries `turn == "operator"` because it is nobody's move, so the state
    /// is part of the predicate.
    public var awaitingOperator: Bool {
        state == "open" && turn == "operator"
    }

    /// What the agent wrote since the operator last replied, or nil when it did not. A notification
    /// says this and not the question again. rafiki's `replySQL` (`pkg/pushdb/outbox.go`) has the
    /// same rule for phones.
    public var newReply: String? {
        guard
            let last = events.filter({ $0.authorKind == "operator" && $0.kind == "reply" })
                .map(\.seq).max()
        else { return nil }
        let replies = events.filter {
            $0.authorKind == "asker" && $0.kind == "reply" && $0.seq > last
        }
        guard !replies.isEmpty else { return nil }
        return replies.sorted { $0.seq < $1.seq }.map(\.text).joined(separator: "\n")
    }
}

/// Which folded questions deserve an automatic pop-up.
public enum QuestionAutoOpen {
    /// A question older than this was not just asked: a stream that replays
    /// what it already knew after a relaunch or a reconnect must not pop a
    /// window for a question the operator has long since seen.
    public static let maxAge: TimeInterval = 10 * 60

    /// The questions in `after` that this change made the operator's to
    /// answer: new ones, ones whose turn came back to the operator, and ones
    /// the asker handed back at a higher revision. A question the operator
    /// already held at the same revision is not new. Oldest first.
    public static func newlyActionable(
        before: [String: Rafiki_V1_Question],
        after: [String: Rafiki_V1_Question],
        now: Date
    ) -> [Rafiki_V1_Question] {
        after.values
            .filter { question in
                guard question.awaitingOperator, let id = QuestionIdentity.id(of: question)
                else { return false }
                let stamp =
                    question.hasUpdatedAt
                    ? question.updatedAt
                    : (question.hasCreatedAt ? question.createdAt : nil)
                guard let stamp, now.timeIntervalSince(date(stamp)) <= maxAge else { return false }
                guard let held = before[id] else { return true }
                return !held.awaitingOperator || question.rev > held.rev
            }
            .sorted { left, right in
                let l = left.hasCreatedAt ? date(left.createdAt) : .distantPast
                let r = right.hasCreatedAt ? date(right.createdAt) : .distantPast
                return l == r ? left.id < right.id : l < r
            }
    }
}

/// What the question surfaces derive from the questions. A function of the
/// questions alone, so the views carry no rules of their own.
public enum QuestionVisibility {
    /// The round a question belongs to: the questions with the same non-empty
    /// `group_id`. A question with no group is a round of one, which keeps the
    /// accept button's rule the same for both shapes.
    public static func round(
        of question: Rafiki_V1_Question,
        in questions: [Rafiki_V1_Question]
    ) -> [Rafiki_V1_Question] {
        guard let group = QuestionIdentity.id(question.groupID) else { return [question] }
        return
            questions
            .filter { QuestionIdentity.id($0.groupID) == group }
            .sorted(by: ordered)
    }

    /// Whether a round can be accepted in one action: every question in it is
    /// the operator's turn and every one carries a recommendation. A round
    /// with an asker turn or a question without a recommendation must be
    /// answered one by one.
    public static func canAcceptRecommended(_ round: [Rafiki_V1_Question]) -> Bool {
        guard !round.isEmpty else { return false }
        return round.allSatisfy {
            $0.awaitingOperator
                && QuestionIdentity.id($0.recommended) != nil
        }
    }

    /// Whether a question gets a reply box. A question whose asker is durably
    /// closed can still be answered or withdrawn, but a reply reaches nobody.
    public static func canReply(_ question: Rafiki_V1_Question) -> Bool {
        question.state == "open" && !question.askerClosed
    }

    /// Oldest first, with an absent timestamp last and `seq`/`id` breaking ties
    /// so the order is stable across refreshes.
    public static func ordered(_ left: Rafiki_V1_Question, _ right: Rafiki_V1_Question) -> Bool {
        let l = left.hasCreatedAt ? left.createdAt : nil
        let r = right.hasCreatedAt ? right.createdAt : nil
        switch (l, r) {
        case (let leftStamp?, let rightStamp?):
            if leftStamp.seconds != rightStamp.seconds || leftStamp.nanos != rightStamp.nanos {
                return earlier(leftStamp, rightStamp)
            }
        case (nil, .some):
            return false
        case (.some, nil):
            return true
        case (nil, nil):
            break
        }
        if left.seq != right.seq { return left.seq < right.seq }
        return left.id < right.id
    }
}

/// The answer form's rules: how the rows are numbered, what the form sends,
/// what a digit key does and how a question's thread reads.
public enum QuestionAnswerForm {
    /// Other is the last row of every question and is always numbered zero, so
    /// the agent's own option keys never reach the operator as anything but a
    /// number.
    public static let otherNumber = 0

    /// Which row the form answers with.
    public enum Selection: Hashable, Sendable {
        /// One of the question's options, by the key the asker gave it.
        case option(String)
        /// The operator's own words.
        case other
    }

    /// A command-digit's meaning. The digit is never a bare keystroke on a
    /// surface with text fields: the command modifier is what makes it a
    /// shortcut, so it means the same thing whether or not a field holds the
    /// keyboard.
    public enum DigitAction: Equatable, Sendable {
        /// Answer with the option at this one-based number.
        case answer(option: Int)
        /// Answer with the operator's own words, or go to that field when there are none.
        case other
        case none
    }

    /// The number an option displays as: one-based, in the order the asker
    /// gave the options.
    public static func displayNumber(forOptionAt index: Int) -> Int { index + 1 }

    /// How a number is drawn beside its row. macOS draws the command chord the
    /// operator actually presses; iOS has no such chord, so it draws the
    /// number alone.
    public static func shortcutLabel(number: Int, showsCommand: Bool) -> String {
        showsCommand ? "⌘\(number)" : "\(number)."
    }

    /// The key a command-Return answers with: the option the asker recommends,
    /// when the question still offers it. No recommendation, or one that names
    /// no offered option, leaves the chord with nothing to do.
    public static func recommendedAnswerKey(
        options: [Rafiki_V1_QuestionOption],
        recommended: String?
    ) -> String? {
        guard let recommended,
            options.contains(where: { $0.key == recommended })
        else { return nil }
        return recommended
    }

    /// The row the form starts on: the option the asker recommends, when it
    /// names one the question still offers.
    public static func initialSelection(
        options: [Rafiki_V1_QuestionOption],
        recommended: String?
    ) -> Selection? {
        guard let recommended,
            options.contains(where: { $0.key == recommended })
        else { return nil }
        return .option(recommended)
    }

    /// The answer the form holds, or nil while nothing can be sent. Everything typed goes with
    /// it, the picked row's own text first, so no answer leaves words behind. Other is refused
    /// while nothing is typed, because the text is the answer.
    ///
    /// Whitespace is only used to decide emptiness: the operator's text and the
    /// agent's option key are sent as typed.
    public static func answerPayload(
        selection: Selection?,
        comment: String,
        otherText: String,
        reply: String = ""
    ) -> QuestionAnswerBody? {
        func typed(_ parts: String...) -> String? {
            let kept = parts.filter {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return kept.isEmpty ? nil : kept.joined(separator: "\n\n")
        }
        switch selection {
        case .option(let key):
            let isBlank = key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            guard !isBlank else { return nil }
            return QuestionAnswerBody(key: key, text: typed(comment, otherText, reply))
        case .other:
            guard let text = typed(otherText, comment, reply) else { return nil }
            return QuestionAnswerBody(key: nil, text: text)
        case nil:
            return nil
        }
    }

    /// The digit a key press types, or nil when the character is not one of the
    /// ASCII digits `0` through `9`.
    public static func digit(_ character: Character) -> Int? {
        guard ("0"..."9").contains(character) else { return nil }
        return character.wholeNumberValue
    }

    /// What a command-digit does. A number past the last option does nothing.
    public static func digitAction(
        _ digit: Int,
        optionsCount: Int
    ) -> DigitAction {
        if digit == otherNumber { return .other }
        guard (1...9).contains(digit), digit <= optionsCount else { return .none }
        return .answer(option: digit)
    }

    /// The next open question that is the operator's to answer, strictly after
    /// the given one.
    public static func nextOperatorTurn(
        after id: String,
        in questions: [Rafiki_V1_Question]
    ) -> Rafiki_V1_Question? {
        let key = QuestionIdentity.id(id)
        let start =
            questions.firstIndex(where: { QuestionIdentity.id(of: $0) == key }).map { $0 + 1 } ?? 0
        return questions.dropFirst(start).first {
            $0.awaitingOperator && QuestionIdentity.id(of: $0) != nil
        }
    }

    /// A question's thread as conversation rows, oldest first.
    public static func conversationRows(
        events: [Rafiki_V1_QuestionEvent]
    ) -> [QuestionConversationRow] {
        rows(events: events)
    }

    /// The thread with the answered row naming what the operator picked.
    public static func conversationRows(
        events: [Rafiki_V1_QuestionEvent],
        options: [Rafiki_V1_QuestionOption],
        answerKey: String
    ) -> [QuestionConversationRow] {
        rows(events: events).map { row in
            guard case .answered(let text) = row else { return row }
            return .answered(
                answeredLabel(text: text, options: options, answerKey: answerKey))
        }
    }

    private static func rows(
        events: [Rafiki_V1_QuestionEvent]
    ) -> [QuestionConversationRow] {
        events
            .sorted { $0.seq < $1.seq }
            .compactMap { event -> QuestionConversationRow? in
                let text = event.text.trimmingCharacters(in: .whitespacesAndNewlines)
                switch event.kind {
                case "create":
                    return .opening
                case "reply":
                    guard !text.isEmpty else { return nil }
                    return event.authorKind == "operator"
                        ? .operatorReply(text)
                        : .askerReply(text)
                case "edit":
                    return .updated(rev: event.rev + 1)
                case "withdraw":
                    return event.authorKind == "operator" ? .operatorDismissed : .askerWithdrew
                case "answer":
                    return .answered(text.isEmpty ? nil : text)
                default:
                    return nil
                }
            }
    }

    /// What an answered row names after `Answered: `, or nil when neither the
    /// event nor the record says what was picked.
    public static func answeredLabel(
        text: String?,
        options: [Rafiki_V1_QuestionOption],
        answerKey: String
    ) -> String? {
        let trimmedText = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedText.isEmpty { return trimmedText }
        let key = answerKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        guard let option = options.first(where: { $0.key == key }) else { return key }
        let label = option.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return label.isEmpty ? key : label
    }
}

/// One row of a question's thread.
public enum QuestionConversationRow: Equatable, Sendable {
    /// The question's `create` event: the opening row, drawn with the title.
    case opening
    /// A reply the operator sent, drawn on the trailing side.
    case operatorReply(String)
    /// A reply the asker sent, drawn on the leading side.
    case askerReply(String)
    /// The asker edited the question; the row names the revision it produced.
    case updated(rev: Int64)
    case askerWithdrew
    case operatorDismissed
    /// The operator answered, with the answer's text when it carried one.
    case answered(String?)
}

/// The body of an answer: the picked option's key (nil when the answer is the
/// operator's own text) and the text (nil when there is none).
public struct QuestionAnswerBody: Equatable, Sendable {
    public let key: String?
    public let text: String?

    public init(key: String?, text: String?) {
        self.key = key
        self.text = text
    }
}

/// The operator's unsent answer to one question: the revision it will be sent
/// at and what the form holds. Every action carries the revision the operator
/// saw, so a question that changed under them is refused rather than answered
/// at the wrong revision.
public struct QuestionDraft: Equatable, Sendable {
    public private(set) var rev: Int64
    /// The row the form answers with, nil while nothing is picked.
    public var selection: QuestionAnswerForm.Selection?
    /// The option key the operator picked that the question's current revision
    /// no longer offers. Held explicitly rather than cleared: the pick and the
    /// comment stay on screen, Answer stays disabled, and the operator is told
    /// to choose again instead of the pick silently becoming another answer.
    public private(set) var unavailableKey: String?
    /// The comment on a picked option.
    public var comment: String
    /// The text of the Other row, which is itself the answer.
    public var otherText: String
    /// Whether the operator picked the row, rather than the form preselecting it.
    private var isPicked = false

    public init(question: Rafiki_V1_Question) {
        rev = question.rev
        selection = QuestionAnswerForm.initialSelection(
            options: question.options,
            recommended: QuestionIdentity.id(question.recommended)
        )
        unavailableKey = nil
        comment = ""
        otherText = ""
    }

    /// The answer body the form would send, or nil while nothing is ready. A
    /// pick the current revision dropped cannot be sent, so it answers nil.
    ///
    /// `reply` is the text waiting in the question's reply box.
    public func payload(reply: String) -> QuestionAnswerBody? {
        guard unavailableKey == nil else { return nil }
        return payload(for: selection, reply: reply)
    }

    /// The answer a shortcut sends for `selection`, exactly as the Answer button would send it
    /// with that row picked.
    public func payload(
        for selection: QuestionAnswerForm.Selection?, reply: String
    ) -> QuestionAnswerBody? {
        QuestionAnswerForm.answerPayload(
            selection: selection, comment: comment, otherText: otherText, reply: reply)
    }

    /// Pick a row, clearing any pick the last stale revision made unavailable.
    public mutating func choose(_ selection: QuestionAnswerForm.Selection?) {
        self.selection = selection
        unavailableKey = nil
        isPicked = true
    }

    /// Moves the draft to the revision the form now shows, so that the answer is sent at the
    /// revision the operator reads. A row only the form preselected follows the new
    /// recommendation; a pick or a typed text is kept as `apply(stale:)` keeps it. Returns what
    /// is new since `shown`, or nil when the draft is at that revision already.
    public mutating func follow(
        _ question: Rafiki_V1_Question, shown: Rafiki_V1_Question?
    ) -> QuestionNews? {
        guard question.rev > rev else { return nil }
        let hasInput =
            isPicked || QuestionTypedText.hasText(comment) || QuestionTypedText.hasText(otherText)
        if hasInput {
            apply(stale: question)
        } else {
            self = QuestionDraft(question: question)
        }
        return QuestionNews(from: shown, to: question)
    }

    /// Fold a newer revision in after a stale refusal: the comment and the
    /// Other text survive, the revision becomes the one the question must now
    /// be answered at, and a picked option the new revision dropped is kept
    /// but marked unavailable.
    public mutating func apply(stale question: Rafiki_V1_Question) {
        rev = question.rev
        guard case .option(let key)? = selection else {
            unavailableKey = nil
            return
        }
        let stillOffered = question.options.contains(where: { $0.key == key })
        unavailableKey = stillOffered ? nil : key
    }

    /// The banner a stale refusal shows: the revision the operator acted at and
    /// the one now on screen. When both sides name the same revision the banner
    /// states the change without pretending the question moved twice.
    public static func banner(old: Int64, new: Int64) -> String {
        old == new ? "Question changed" : "Question changed (rev \(old) → \(new))"
    }
}

/// What a newer revision of a question on the screen brings.
public enum QuestionNews: Equatable, Sendable {
    /// Another title, text or choice of answers.
    case question
    /// An entry in the thread that the operator did not write.
    case thread
    /// Only what the operator did.
    case own

    public init(from old: Rafiki_V1_Question?, to new: Rafiki_V1_Question) {
        guard let old else {
            self = .question
            return
        }
        if old.title != new.title || old.body != new.body || old.options != new.options
            || old.recommended != new.recommended || old.reason != new.reason
        {
            self = .question
            return
        }
        let seen = Set(old.events.map(\.seq))
        let isOwn = new.events.allSatisfy { seen.contains($0.seq) || $0.authorKind == "operator" }
        self = isOwn ? .own : .thread
    }
}

/// What one press of a round's accept sends: the exact ids and revisions it
/// will use.
public struct QuestionRoundAccept: Equatable, Sendable {
    public let groupID: String
    public let items: [Rafiki_V1_QuestionRev]
    public let ids: Set<String>
    /// The revision sent for each question, keyed by its trimmed id.
    public let revisions: [String: Int64]

    public init?(round: [Rafiki_V1_Question]) {
        self.init(round: round, revisions: [:])
    }

    public init?(round: [Rafiki_V1_Question], revisions: [String: Int64]) {
        guard let first = round.first, let group = QuestionIdentity.id(first.groupID) else {
            return nil
        }
        groupID = group
        var items: [Rafiki_V1_QuestionRev] = []
        var sent: [String: Int64] = [:]
        var keys: Set<String> = []
        for question in round {
            let key = QuestionIdentity.id(of: question)
            let rev = key.flatMap { revisions[$0] } ?? question.rev
            if let key {
                sent[key] = rev
                keys.insert(key)
            }
            items.append(
                Rafiki_V1_QuestionRev.with {
                    $0.id = question.id
                    $0.rev = rev
                })
        }
        self.items = items
        self.ids = keys
        self.revisions = sent
    }
}

/// The modifier set a paging chord is read from, with the flags the sheet
/// compares and no view framework involved.
public struct QuestionModifiers: OptionSet, Sendable, Equatable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let command = QuestionModifiers(rawValue: 1 << 0)
    public static let option = QuestionModifiers(rawValue: 1 << 1)
    public static let shift = QuestionModifiers(rawValue: 1 << 2)
    public static let control = QuestionModifiers(rawValue: 1 << 3)
}

/// The pure choices the sheet makes about its pages.
public enum QuestionSheetLogic {
    /// The page the sheet opens on: the start question when the list holds it,
    /// otherwise the first question the operator can answer, otherwise the
    /// first.
    public static func startIndex(in questions: [Rafiki_V1_Question], start: String) -> Int {
        if let key = QuestionIdentity.id(start),
            let index = questions.firstIndex(where: { QuestionIdentity.id(of: $0) == key })
        {
            return index
        }
        if let index = questions.firstIndex(where: { $0.awaitingOperator }) { return index }
        return 0
    }

    /// What a command-digit does on this surface. Only an action already in
    /// flight takes it away.
    public static func digitPress(
        _ digit: Int,
        optionsCount: Int,
        inFlight: Bool
    ) -> QuestionAnswerForm.DigitAction {
        guard !inFlight else { return .none }
        return QuestionAnswerForm.digitAction(digit, optionsCount: optionsCount)
    }

    /// What a command-Return sends: the draft's own answer, or nil when there
    /// is nothing to send or an action is in flight.
    public static func submitPress(
        draft: QuestionDraft,
        reply: String,
        inFlight: Bool
    ) -> QuestionAnswerBody? {
        guard !inFlight else { return nil }
        return draft.payload(reply: reply)
    }

    /// The row an up or down arrow picks: one step in `direction` (-1 or 1) through the options and
    /// then Other. With nothing picked, down takes the first row and up the last.
    public static func nextSelection(
        after selection: QuestionAnswerForm.Selection?, by direction: Int, options: [String]
    ) -> QuestionAnswerForm.Selection {
        let rows = options.map(QuestionAnswerForm.Selection.option) + [.other]
        guard let selection, let index = rows.firstIndex(of: selection) else {
            return direction > 0 ? rows[0] : rows[rows.count - 1]
        }
        return rows[min(max(index + direction, 0), rows.count - 1)]
    }

    /// Whether an arrow with these modifiers changes the question. `⌘` does unless a text field
    /// holds text, where it moves the cursor to the end of the line. `⌥⌘` always does.
    public static func pages(with modifiers: QuestionModifiers, whileEditingText hasText: Bool) -> Bool {
        modifiers == [.command, .option] || (modifiers == .command && !hasText)
    }

    /// The page a command-arrow moves to: one step in `direction` (-1 or 1), or
    /// nil at either end, with one page, or while an action is in flight.
    public static func pageMove(
        _ direction: Int,
        index: Int,
        count: Int,
        inFlight: Bool
    ) -> Int? {
        guard !inFlight, count > 1 else { return nil }
        let target = index + direction
        guard (0..<count).contains(target) else { return nil }
        return target
    }

    /// What Return in a multi-line answer field does. Plain Return sends the
    /// form; shift-Return is the newline the field types itself.
    public static func returnSends(shift: Bool) -> Bool {
        !shift
    }

    /// Whether the narrow layout's answer form has scrolled fully out of view.
    public static func formIsScrolledOut(bottomEdge: CGFloat) -> Bool {
        bottomEdge <= 0
    }

}

private func date(_ stamp: Google_Protobuf_Timestamp) -> Date {
    Date(
        timeIntervalSince1970: TimeInterval(stamp.seconds)
            + TimeInterval(stamp.nanos) / 1_000_000_000)
}

private func earlier(_ left: Google_Protobuf_Timestamp, _ right: Google_Protobuf_Timestamp) -> Bool {
    left.seconds < right.seconds || (left.seconds == right.seconds && left.nanos < right.nanos)
}
