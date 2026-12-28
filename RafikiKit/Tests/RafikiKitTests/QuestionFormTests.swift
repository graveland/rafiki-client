import CoreGraphics
import Foundation
import RafikiSDK
import SwiftProtobuf
import Testing

@testable import RafikiKit

@Suite struct QuestionFormTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func stamp(_ date: Date) -> Google_Protobuf_Timestamp {
        var value = Google_Protobuf_Timestamp()
        let seconds = date.timeIntervalSince1970
        let whole = Int64(seconds.rounded(.down))
        value.seconds = whole
        value.nanos = Int32(((seconds - Double(whole)) * 1_000_000_000).rounded())
        return value
    }

    private func option(_ key: String, _ label: String, detail: String = "")
        -> Rafiki_V1_QuestionOption
    {
        Rafiki_V1_QuestionOption.with {
            $0.key = key
            $0.label = label
            $0.detail = detail
        }
    }

    private func event(
        seq: Int64,
        authorKind: String,
        kind: String,
        rev: Int64 = 1,
        text: String = ""
    ) -> Rafiki_V1_QuestionEvent {
        Rafiki_V1_QuestionEvent.with {
            $0.seq = seq
            $0.authorKind = authorKind
            $0.author = authorKind == "operator" ? "u1" : "c1"
            $0.kind = kind
            $0.rev = rev
            $0.text = text
        }
    }

    private func question(
        id: String = "q1",
        state: String = "open",
        turn: String = "operator",
        rev: Int64 = 3,
        seq: Int64 = 1,
        title: String = "Which file?",
        groupID: String = "",
        recommended: String = "",
        answerKey: String = "",
        askerClosed: Bool = false,
        options: [Rafiki_V1_QuestionOption] = [],
        events: [Rafiki_V1_QuestionEvent] = [],
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) -> Rafiki_V1_Question {
        Rafiki_V1_Question.with { value in
            value.id = id
            value.state = state
            value.turn = turn
            value.rev = rev
            value.seq = seq
            value.title = title
            value.groupID = groupID
            value.recommended = recommended
            value.answerKey = answerKey
            value.askerClosed = askerClosed
            value.options = options
            value.events = events
            if let createdAt { value.createdAt = stamp(createdAt) }
            if let updatedAt { value.updatedAt = stamp(updatedAt) }
        }
    }

    private func map(_ questions: [Rafiki_V1_Question]) -> [String: Rafiki_V1_Question] {
        Dictionary(uniqueKeysWithValues: questions.map { ($0.id, $0) })
    }

    private func newly(
        before: [String: Rafiki_V1_Question] = [:],
        after: [Rafiki_V1_Question]
    ) -> [String] {
        QuestionAutoOpen.newlyActionable(before: before, after: map(after), now: now)
            .map(\.id)
    }

    private func fresh(
        id: String = "q1",
        turn: String = "operator",
        rev: Int64 = 1,
        stamp: Date? = nil
    ) -> Rafiki_V1_Question {
        let when = stamp ?? now.addingTimeInterval(-30)
        return question(
            id: id, turn: turn, rev: rev, seq: rev, createdAt: when, updatedAt: when)
    }

    // MARK: - Awaiting and visibility

    @Test func awaitingOperatorReadsTheStateAsWellAsTheTurn() {
        #expect(question(turn: "operator").awaitingOperator)
        #expect(question(turn: "asker").awaitingOperator == false)
        #expect(question(state: "answered", turn: "operator").awaitingOperator == false)
        #expect(question(state: "withdrawn", turn: "operator").awaitingOperator == false)
    }

    @Test func aRoundGroupsByGroupID() {
        let first = question(id: "q1", groupID: "g1", createdAt: Date(timeIntervalSince1970: 10))
        let second = question(id: "q2", groupID: "g1", createdAt: Date(timeIntervalSince1970: 20))
        let ungrouped = question(id: "q3", groupID: "")

        let round = QuestionVisibility.round(of: first, in: [ungrouped, second, first])
        #expect(round.map(\.id) == ["q1", "q2"])
    }

    @Test func anUngroupedQuestionIsARoundOfOne() {
        let ungrouped = question(id: "q4", groupID: "")
        let round = QuestionVisibility.round(of: ungrouped, in: [question(id: "q1")])
        #expect(round.map(\.id) == ["q4"])
    }

    @Test func canAcceptRecommendedRejectsRoundWithMissingRecommendation() {
        let round = [
            question(id: "q1", recommended: "a"),
            question(id: "q2", recommended: ""),
        ]
        #expect(QuestionVisibility.canAcceptRecommended(round) == false)
    }

    @Test func canAcceptRecommendedRejectsAskerTurn() {
        let round = [
            question(id: "q1", recommended: "a"),
            question(id: "q2", turn: "asker", recommended: "a"),
        ]
        #expect(QuestionVisibility.canAcceptRecommended(round) == false)
    }

    @Test func canAcceptRecommendedAcceptsAFullRound() {
        let round = [
            question(id: "q1", recommended: "a"),
            question(id: "q2", recommended: "b"),
        ]
        #expect(QuestionVisibility.canAcceptRecommended(round))
        #expect(QuestionVisibility.canAcceptRecommended([]) == false)
    }

    @Test func canReplyForbidsAClosedAsker() {
        #expect(QuestionVisibility.canReply(question(askerClosed: false)))
        #expect(QuestionVisibility.canReply(question(askerClosed: true)) == false)
        #expect(QuestionVisibility.canReply(question(state: "answered")) == false)
        #expect(QuestionVisibility.canReply(question(state: "withdrawn")) == false)
    }

    // MARK: - Answer form

    @Test func optionsAreNumberedFromOneAndOtherIsZero() {
        #expect(QuestionAnswerForm.displayNumber(forOptionAt: 0) == 1)
        #expect(QuestionAnswerForm.displayNumber(forOptionAt: 2) == 3)
        #expect(QuestionAnswerForm.otherNumber == 0)
    }

    @Test func theRecommendedOptionIsPreselected() {
        let options = [option("a", "First"), option("b", "Second")]
        #expect(
            QuestionAnswerForm.initialSelection(options: options, recommended: "b")
                == .option("b"))
        #expect(QuestionAnswerForm.initialSelection(options: options, recommended: nil) == nil)
        #expect(QuestionAnswerForm.initialSelection(options: options, recommended: "gone") == nil)
    }

    @Test func aPickedOptionAnswersWithItsKeyAndTheCommentAsTyped() {
        #expect(
            QuestionAnswerForm.answerPayload(
                selection: .option("b"), comment: "  prefer b  ", otherText: "")
                == QuestionAnswerBody(key: "b", text: "  prefer b  "))
        #expect(
            QuestionAnswerForm.answerPayload(
                selection: .option("b"), comment: "   ", otherText: "")
                == QuestionAnswerBody(key: "b", text: nil))
    }

    @Test func otherAnswersWithItsTextAsTypedAndNoKey() {
        #expect(
            QuestionAnswerForm.answerPayload(
                selection: .other, comment: "", otherText: "  port 8080  ")
                == QuestionAnswerBody(key: nil, text: "  port 8080  "))
        #expect(
            QuestionAnswerForm.answerPayload(
                selection: .other, comment: "", otherText: "line one\nline two ")
                == QuestionAnswerBody(key: nil, text: "line one\nline two "))
    }

    @Test func otherWithBlankTextIsRefused() {
        #expect(
            QuestionAnswerForm.answerPayload(
                selection: .other, comment: " ", otherText: "  ") == nil)
        #expect(
            QuestionAnswerForm.answerPayload(selection: .other, comment: "", otherText: "")
                == nil)
        #expect(
            QuestionAnswerForm.answerPayload(selection: .other, comment: "", otherText: "\n\t  \n")
                == nil)
    }

    @Test func aPickedOptionSendsItsKeyAsTyped() {
        #expect(
            QuestionAnswerForm.answerPayload(
                selection: .option(" b "), comment: "", otherText: "")
                == QuestionAnswerBody(key: " b ", text: nil))
        #expect(
            QuestionAnswerForm.answerPayload(
                selection: .option("   "), comment: "", otherText: "") == nil)
    }

    @Test func noSelectionSendsNothing() {
        #expect(
            QuestionAnswerForm.answerPayload(
                selection: nil, comment: "typed", otherText: "typed") == nil)
    }

    @Test func theNextOperatorTurnSkipsAnAskerTurn() {
        let questions = [
            question(id: "a"),
            question(id: "b", turn: "asker"),
            question(id: "c"),
        ]
        #expect(
            QuestionAnswerForm.nextOperatorTurn(after: "a", in: questions)?.id == "c")
    }

    @Test func thereIsNoNextOperatorTurnAfterTheLastOne() {
        let questions = [question(id: "a"), question(id: "b", turn: "asker")]
        #expect(QuestionAnswerForm.nextOperatorTurn(after: "a", in: questions) == nil)
    }

    @Test func theNextOperatorTurnSkipsAQuestionThatCannotBeKeyed() {
        let questions = [
            question(id: "a"),
            question(id: ""),
            question(id: "c"),
        ]
        #expect(
            QuestionAnswerForm.nextOperatorTurn(after: "a", in: questions)?.id == "c")
    }

    @Test func aCommandDigitAnswersWithThatOption() {
        #expect(QuestionAnswerForm.digitAction(2, optionsCount: 3) == .answer(option: 2))
        #expect(QuestionAnswerForm.digitAction(9, optionsCount: 9) == .answer(option: 9))
    }

    @Test func commandZeroFocusesOther() {
        #expect(QuestionAnswerForm.digitAction(0, optionsCount: 3) == .other)
        #expect(QuestionAnswerForm.digitAction(0, optionsCount: 0) == .other)
    }

    @Test func shortcutLabelNamesTheChordWhereThereIsOne() {
        #expect(QuestionAnswerForm.shortcutLabel(number: 1, showsCommand: true) == "⌘1")
        #expect(QuestionAnswerForm.shortcutLabel(number: 0, showsCommand: true) == "⌘0")
        #expect(QuestionAnswerForm.shortcutLabel(number: 1, showsCommand: false) == "1.")
        #expect(QuestionAnswerForm.shortcutLabel(number: 0, showsCommand: false) == "0.")
    }

    @Test func recommendedAnswerKeyNamesAnOfferedRecommendation() {
        let options = [option("a", "First"), option("b", "Second")]
        #expect(
            QuestionAnswerForm.recommendedAnswerKey(options: options, recommended: "b") == "b")
        #expect(
            QuestionAnswerForm.recommendedAnswerKey(options: options, recommended: nil) == nil)
        #expect(
            QuestionAnswerForm.recommendedAnswerKey(options: options, recommended: "gone") == nil)
        #expect(
            QuestionAnswerForm.recommendedAnswerKey(options: [], recommended: "a") == nil)
    }

    @Test func onlyTheAsciiDigitsAreShortcuts() {
        #expect(QuestionAnswerForm.digit("0") == 0)
        #expect(QuestionAnswerForm.digit("9") == 9)
        #expect(QuestionAnswerForm.digit("٣") == nil)
        #expect(QuestionAnswerForm.digit("१") == nil)
        #expect(QuestionAnswerForm.digit("a") == nil)
        #expect(QuestionAnswerForm.digit(" ") == nil)
    }

    @Test func aDigitPastTheLastOptionDoesNothing() {
        #expect(QuestionAnswerForm.digitAction(4, optionsCount: 3) == .none)
        #expect(QuestionAnswerForm.digitAction(1, optionsCount: 0) == .none)
    }

    // MARK: - Conversation

    @Test func conversationRowsCoverEveryEventKind() {
        let events = [
            event(seq: 1, authorKind: "asker", kind: "create"),
            event(seq: 2, authorKind: "asker", kind: "reply", text: "here is more"),
            event(seq: 3, authorKind: "operator", kind: "reply", text: "thanks"),
            event(seq: 4, authorKind: "asker", kind: "edit", rev: 2),
            event(seq: 5, authorKind: "operator", kind: "answer", rev: 3, text: "do both"),
            event(seq: 6, authorKind: "asker", kind: "withdraw", rev: 4),
            event(seq: 7, authorKind: "operator", kind: "withdraw", rev: 5),
        ]
        #expect(
            QuestionAnswerForm.conversationRows(events: events) == [
                .opening,
                .askerReply("here is more"),
                .operatorReply("thanks"),
                .updated(rev: 3),
                .answered("do both"),
                .askerWithdrew,
                .operatorDismissed,
            ])
    }

    @Test func conversationRowsReadOldestFirstWhateverOrderTheyArrive() {
        let events = [
            event(seq: 3, authorKind: "operator", kind: "reply", text: "second"),
            event(seq: 1, authorKind: "asker", kind: "create"),
            event(seq: 2, authorKind: "asker", kind: "reply", text: "first"),
        ]
        #expect(
            QuestionAnswerForm.conversationRows(events: events) == [
                .opening,
                .askerReply("first"),
                .operatorReply("second"),
            ])
    }

    @Test func conversationRowsDropAnEmptyReplyAndAnUnknownKind() {
        let events = [
            event(seq: 1, authorKind: "asker", kind: "create"),
            event(seq: 2, authorKind: "asker", kind: "reply", text: "   "),
            event(seq: 3, authorKind: "asker", kind: "group"),
            event(seq: 4, authorKind: "operator", kind: "answer"),
        ]
        #expect(
            QuestionAnswerForm.conversationRows(events: events) == [.opening, .answered(nil)])
    }

    @Test func answeredRowNamesTheOptionLabelWhenTheEventCarriesNoText() {
        let events = [
            event(seq: 1, authorKind: "asker", kind: "create"),
            event(seq: 2, authorKind: "operator", kind: "answer"),
        ]
        let options = [option("a", "First"), option("b", "Second")]
        #expect(
            QuestionAnswerForm.conversationRows(
                events: events, options: options, answerKey: "b")
                == [.opening, .answered("Second")])
    }

    @Test func answeredRowFallsBackToTheKeyWhenTheOptionHasNoLabel() {
        let events = [event(seq: 1, authorKind: "operator", kind: "answer")]
        #expect(
            QuestionAnswerForm.conversationRows(
                events: events, options: [option("b", "")], answerKey: "b")
                == [.answered("b")])
    }

    @Test func answeredRowPrefersTheEventTextOverTheKey() {
        let events = [
            event(seq: 1, authorKind: "asker", kind: "create"),
            event(seq: 2, authorKind: "operator", kind: "answer", text: "do both"),
        ]
        let options = [option("a", "First"), option("b", "Second")]
        #expect(
            QuestionAnswerForm.conversationRows(
                events: events, options: options, answerKey: "b")
                == [.opening, .answered("do both")])
    }

    @Test func answeredRowShowsTheOtherText() {
        let events = [
            event(seq: 1, authorKind: "operator", kind: "answer", text: "  port 8080  ")
        ]
        #expect(
            QuestionAnswerForm.conversationRows(events: events, options: [], answerKey: "")
                == [.answered("port 8080")])
    }

    @Test func answeredRowStaysBareWhenNothingNamesTheAnswer() {
        let events = [event(seq: 1, authorKind: "operator", kind: "answer")]
        #expect(
            QuestionAnswerForm.conversationRows(events: events, options: [], answerKey: "")
                == [.answered(nil)])
    }

    // MARK: - Draft

    @Test func aShortcutAnswerCarriesTheTypedComment() {
        var draft = QuestionDraft(
            question: question(
                rev: 1, recommended: "a",
                options: [option("a", "First"), option("b", "Second")]))
        draft.comment = "2"
        #expect(
            draft.payload(for: .option("b"), reply: "") == QuestionAnswerBody(key: "b", text: "2"))
    }

    @Test func everyAnswerCarriesEverythingTyped() {
        var draft = QuestionDraft(
            question: question(
                rev: 1, recommended: "a",
                options: [option("a", "First"), option("b", "Second")]))
        draft.comment = "note"
        draft.otherText = "own words"
        #expect(
            draft.payload(for: .option("b"), reply: "aside")
                == QuestionAnswerBody(key: "b", text: "note\n\nown words\n\naside"))
        #expect(
            draft.payload(for: .other, reply: "aside")
                == QuestionAnswerBody(key: nil, text: "own words\n\nnote\n\naside"))
        #expect(
            QuestionSheetLogic.submitPress(draft: draft, reply: "aside", inFlight: false)
                == QuestionAnswerBody(key: "a", text: "note\n\nown words\n\naside"))
    }

    @Test func aReplyAloneIsAnAnswerInYourOwnWords() {
        let draft = QuestionDraft(question: question(rev: 1, recommended: "", options: []))
        #expect(
            draft.payload(for: .other, reply: "just do it")
                == QuestionAnswerBody(key: nil, text: "just do it"))
        #expect(draft.payload(for: .other, reply: " \n") == nil)
    }

    @Test func aShortcutAnswerWithNoCommentSendsNoText() {
        var draft = QuestionDraft(
            question: question(
                rev: 1, recommended: "a",
                options: [option("a", "First"), option("b", "Second")]))
        #expect(
            draft.payload(for: .option("b"), reply: "") == QuestionAnswerBody(key: "b", text: nil))
        draft.comment = "  \n "
        #expect(
            draft.payload(for: .option("b"), reply: "") == QuestionAnswerBody(key: "b", text: nil))
    }

    @Test func draftPreselectsTheRecommendedOption() {
        let draft = QuestionDraft(
            question: question(
                rev: 2, recommended: "b",
                options: [option("a", "First"), option("b", "Second")]))
        #expect(draft.selection == .option("b"))
        #expect(draft.payload(reply: "") == QuestionAnswerBody(key: "b", text: nil))
        #expect(draft.rev == 2)
    }

    @Test func draftWithoutARecommendationStartsUnpicked() {
        let draft = QuestionDraft(question: question(options: [option("a", "First")]))
        #expect(draft.selection == nil)
        #expect(draft.payload(reply: "") == nil)
    }

    @Test func recommendationThatNamesNoOptionIsNotPreselected() {
        let draft = QuestionDraft(
            question: question(recommended: "gone", options: [option("a", "First")]))
        #expect(draft.selection == nil)
    }

    @Test func freeTextQuestionStartsUnpicked() {
        let draft = QuestionDraft(question: question(rev: 4))
        #expect(draft.selection == nil)
        #expect(draft.payload(reply: "") == nil)
    }

    @Test func pickedOptionCarriesTheCommentAsTyped() {
        var draft = QuestionDraft(question: question(rev: 2, options: [option("a", "First")]))
        draft.selection = .option("a")
        draft.comment = "  the second one is stale  "
        #expect(
            draft.payload(reply: "")
                == QuestionAnswerBody(key: "a", text: "  the second one is stale  "))
    }

    @Test func blankCommentSendsNoText() {
        var draft = QuestionDraft(question: question(rev: 2, options: [option("a", "First")]))
        draft.selection = .option("a")
        draft.comment = "   "
        #expect(draft.payload(reply: "") == QuestionAnswerBody(key: "a", text: nil))
    }

    @Test func otherTextIsTheAnswerAsTypedAndCarriesNoKey() {
        var draft = QuestionDraft(question: question(rev: 4))
        draft.selection = .other
        draft.otherText = "  port 8080  "
        #expect(draft.payload(reply: "") == QuestionAnswerBody(key: nil, text: "  port 8080  "))
    }

    @Test func otherWithoutTextCannotBeAnswered() {
        var draft = QuestionDraft(
            question: question(rev: 4, recommended: "a", options: [option("a", "First")]))
        draft.selection = .other
        draft.otherText = "   "
        #expect(draft.payload(reply: "") == nil)
        draft.otherText = "port 8080"
        #expect(draft.payload(reply: "") != nil)
    }

    @Test func staleKeepsAnExplicitUnavailableSelection() {
        var draft = QuestionDraft(
            question: question(
                rev: 1, recommended: "b",
                options: [option("a", "First"), option("b", "Second")]))
        draft.selection = .option("b")
        draft.comment = "prefer the second"

        draft.apply(
            stale: question(rev: 5, options: [option("a", "First"), option("c", "Third")]))

        #expect(draft.selection == .option("b"))
        #expect(draft.unavailableKey == "b")
        #expect(draft.comment == "prefer the second")
        #expect(draft.rev == 5)
        #expect(draft.payload(reply: "") == nil)

        draft.choose(.option("a"))
        #expect(draft.unavailableKey == nil)
        #expect(draft.payload(reply: "") == QuestionAnswerBody(key: "a", text: "prefer the second"))
    }

    @Test func bannerIsPlainWhenTheWatchAlreadyAdvancedTheDraft() {
        let sentRev: Int64 = 3
        var draft = QuestionDraft(question: question(rev: sentRev))
        let updated = question(rev: 3)
        draft.apply(stale: updated)
        #expect(draft.rev == 3)
        #expect(QuestionDraft.banner(old: sentRev, new: updated.rev) == "Question changed")
    }

    @Test func staleKeepsASelectionThatStillExists() {
        var draft = QuestionDraft(
            question: question(rev: 2, options: [option("a", "First"), option("b", "Second")]))
        draft.selection = .option("a")
        draft.comment = "note"

        draft.apply(
            stale: question(rev: 3, options: [option("a", "First"), option("c", "Third")]))

        #expect(draft.selection == .option("a"))
        #expect(draft.comment == "note")
        #expect(draft.rev == 3)
        #expect(draft.payload(reply: "") == QuestionAnswerBody(key: "a", text: "note"))
    }

    @Test func staleKeepsTheOtherTextAtTheNewRevision() {
        var draft = QuestionDraft(question: question(rev: 1))
        draft.selection = .other
        draft.otherText = "yes, do it"
        draft.apply(stale: question(rev: 9))
        #expect(draft.selection == .other)
        #expect(draft.rev == 9)
        #expect(draft.payload(reply: "") == QuestionAnswerBody(key: nil, text: "yes, do it"))
    }

    @Test func bannerNamesBothRevisions() {
        #expect(QuestionDraft.banner(old: 2, new: 5) == "Question changed (rev 2 → 5)")
        #expect(QuestionDraft.banner(old: 3, new: 3) == "Question changed")
    }

    // MARK: - A question that changes while it is open

    @Test func anUntouchedDraftFollowsTheNewQuestion() {
        let old = question(rev: 1, recommended: "a", options: [option("a", "First")])
        let new = question(
            rev: 2, recommended: "c", options: [option("b", "Second"), option("c", "Third")])
        var draft = QuestionDraft(question: old)
        #expect(draft.follow(new, shown: old) == .question)
        #expect(draft.rev == 2)
        #expect(draft.unavailableKey == nil)
        #expect(draft.payload(reply: "") == QuestionAnswerBody(key: "c", text: nil))
    }

    @Test func aPickOrACommentNeverBecomesAnotherAnswer() {
        let old = question(rev: 1, recommended: "a", options: [option("a", "First")])
        let new = question(rev: 2, recommended: "b", options: [option("b", "Second")])
        var picked = QuestionDraft(question: old)
        picked.choose(.option("a"))
        var commented = QuestionDraft(question: old)
        commented.comment = "because of the first"
        for var draft in [picked, commented] {
            #expect(draft.follow(new, shown: old) == .question)
            #expect(draft.rev == 2)
            #expect(draft.unavailableKey == "a")
            #expect(draft.payload(reply: "") == nil)
        }
    }

    @Test func aReplyMovesTheRevisionAndKeepsTheAnswer() {
        let options = [option("a", "First"), option("b", "Second")]
        let mine = event(seq: 2, authorKind: "operator", kind: "reply")
        let theirs = event(seq: 3, authorKind: "asker", kind: "reply", rev: 2)
        let old = question(rev: 1, recommended: "a", options: options)
        let replied = question(rev: 2, recommended: "a", options: options, events: [mine])
        let answered = question(rev: 3, recommended: "a", options: options, events: [mine, theirs])
        var draft = QuestionDraft(question: old)
        draft.choose(.option("b"))
        #expect(draft.follow(replied, shown: old) == .own)
        #expect(draft.follow(answered, shown: replied) == .thread)
        #expect(draft.rev == 3)
        #expect(draft.payload(reply: "") == QuestionAnswerBody(key: "b", text: nil))
        #expect(draft.follow(answered, shown: replied) == nil)
        #expect(draft.follow(old, shown: answered) == nil)
        #expect(draft.rev == 3)
    }

    // MARK: - Round accept

    @Test func roundAcceptTakesTheExactRevisionsOfTheRound() {
        let round = [
            question(id: "q1", rev: 2, seq: 1, groupID: "g1"),
            question(id: "q2", rev: 5, seq: 2, groupID: "g1"),
        ]
        let accept = QuestionRoundAccept(round: round)
        #expect(accept?.groupID == "g1")
        #expect(accept?.items.map { "\($0.id)@\($0.rev)" } == ["q1@2", "q2@5"])
        #expect(accept?.ids == ["q1", "q2"])
    }

    @Test func roundAcceptRefusesARoundWithoutAGroup() {
        let accept = QuestionRoundAccept(round: [question(groupID: "")])
        #expect(accept == nil)
    }

    // MARK: - Sheet logic

    @Test func startIndexFindsTheRequestedQuestion() {
        let questions = [question(id: "a"), question(id: "b"), question(id: "c")]
        #expect(QuestionSheetLogic.startIndex(in: questions, start: "b") == 1)
    }

    @Test func startIndexFallsBackToTheFirstOperatorTurnQuestion() {
        let questions = [
            question(id: "a", turn: "asker"),
            question(id: "b", turn: "operator"),
        ]
        #expect(QuestionSheetLogic.startIndex(in: questions, start: "gone") == 1)
    }

    @Test func startIndexFallsBackToTheFirstQuestionWithNothingActionable() {
        let questions = [question(id: "a", turn: "asker"), question(id: "b", turn: "asker")]
        #expect(QuestionSheetLogic.startIndex(in: questions, start: "gone") == 0)
    }

    @Test func startIndexOfAnEmptyListIsZero() {
        #expect(QuestionSheetLogic.startIndex(in: [], start: "gone") == 0)
    }

    @Test func commandArrowsPageUnlessTheyWouldMoveTheCursorInText() {
        #expect(QuestionSheetLogic.pages(with: .command, whileEditingText: false))
        #expect(!QuestionSheetLogic.pages(with: .command, whileEditingText: true))
        #expect(QuestionSheetLogic.pages(with: [.command, .option], whileEditingText: true))
        #expect(!QuestionSheetLogic.pages(with: [], whileEditingText: false))
        #expect(!QuestionSheetLogic.pages(with: [.command, .shift], whileEditingText: false))
    }

    @Test func commandArrowsMoveOnePageAndStopAtTheEnds() {
        #expect(QuestionSheetLogic.pageMove(1, index: 0, count: 3, inFlight: false) == 1)
        #expect(QuestionSheetLogic.pageMove(-1, index: 2, count: 3, inFlight: false) == 1)
        #expect(QuestionSheetLogic.pageMove(-1, index: 0, count: 3, inFlight: false) == nil)
        #expect(QuestionSheetLogic.pageMove(1, index: 2, count: 3, inFlight: false) == nil)
        #expect(QuestionSheetLogic.pageMove(1, index: 0, count: 1, inFlight: false) == nil)
        #expect(QuestionSheetLogic.pageMove(1, index: 0, count: 3, inFlight: true) == nil)
    }

    @Test func commandDigitAnswersAndNeedsNoFocus() {
        #expect(
            QuestionSheetLogic.digitPress(2, optionsCount: 3, inFlight: false)
                == .answer(option: 2))
        #expect(
            QuestionSheetLogic.digitPress(0, optionsCount: 3, inFlight: false) == .other)
        #expect(QuestionSheetLogic.digitPress(9, optionsCount: 3, inFlight: false) == .none)
    }

    @Test func commandDigitIsInertWhileAnActionIsInFlight() {
        #expect(
            QuestionSheetLogic.digitPress(1, optionsCount: 3, inFlight: true) == .none)
        let draft = QuestionDraft(
            question: question(
                rev: 1, recommended: "a", options: [option("a", "First")]))
        #expect(QuestionSheetLogic.submitPress(draft: draft, reply: "", inFlight: true) == nil)
    }

    @Test func commandReturnSendsTheFormAsItStands() {
        let options = [option("a", "First"), option("b", "Second")]
        var draft = QuestionDraft(
            question: question(rev: 1, recommended: "b", options: options))
        #expect(
            QuestionSheetLogic.submitPress(draft: draft, reply: "", inFlight: false)
                == QuestionAnswerBody(key: "b", text: nil))

        draft.choose(.option("a"))
        draft.comment = "why"
        #expect(
            QuestionSheetLogic.submitPress(draft: draft, reply: "", inFlight: false)
                == QuestionAnswerBody(key: "a", text: "why"))

        draft.choose(.other)
        draft.comment = ""
        #expect(QuestionSheetLogic.submitPress(draft: draft, reply: "", inFlight: false) == nil)
        draft.otherText = "6"
        #expect(
            QuestionSheetLogic.submitPress(draft: draft, reply: "", inFlight: false)
                == QuestionAnswerBody(key: nil, text: "6"))

        let none = QuestionDraft(
            question: question(rev: 1, recommended: "", options: options))
        #expect(QuestionSheetLogic.submitPress(draft: none, reply: "", inFlight: false) == nil)
    }

    @Test func returnSendsUnlessShiftIsHeld() {
        #expect(QuestionSheetLogic.returnSends(shift: false))
        #expect(QuestionSheetLogic.returnSends(shift: true) == false)
    }

    @Test func theChipWaitsUntilTheFormIsFullyOutOfView() {
        #expect(QuestionSheetLogic.formIsScrolledOut(bottomEdge: 320) == false)
        #expect(QuestionSheetLogic.formIsScrolledOut(bottomEdge: 12) == false)
        #expect(QuestionSheetLogic.formIsScrolledOut(bottomEdge: 0))
        #expect(QuestionSheetLogic.formIsScrolledOut(bottomEdge: -8))
    }

    // MARK: - Auto open

    @Test func aNewOperatorQuestionIsActionable() {
        #expect(newly(after: [fresh()]) == ["q1"])
    }

    @Test func aQuestionAlreadyHeldAtTheSameRevisionIsNotNew() {
        let held = map([fresh()])
        #expect(newly(before: held, after: [fresh()]) == [])
    }

    @Test func anAskerHandBackAtAHigherRevisionIsNew() {
        #expect(newly(before: map([fresh(rev: 1)]), after: [fresh(rev: 2)]) == ["q1"])
    }

    @Test func aTurnReturningToTheOperatorIsNew() {
        #expect(newly(before: map([fresh(turn: "asker")]), after: [fresh()]) == ["q1"])
    }

    @Test func aQuestionWaitingOnTheAskerIsNotActionable() {
        #expect(newly(after: [fresh(turn: "asker")]) == [])
    }

    @Test func aStaleQuestionIsNotActionable() {
        let old = now.addingTimeInterval(-15 * 60)
        #expect(newly(after: [fresh(stamp: old)]) == [])
    }

    @Test func aQuestionWithNoUpdatedAtFallsBackToCreatedAt() {
        let created = now.addingTimeInterval(-30)
        let question = question(seq: 1, createdAt: created, updatedAt: nil)
        #expect(newly(after: [question]) == ["q1"])
    }

    @Test func aQuestionWithNoTimestampIsNotActionable() {
        let question = question(seq: 1, createdAt: nil, updatedAt: nil)
        #expect(newly(after: [question]) == [])
    }

    @Test func theOrderIsOldestFirst() {
        let older = fresh(id: "a", stamp: now.addingTimeInterval(-60))
        let newer = fresh(id: "b", stamp: now.addingTimeInterval(-30))
        #expect(newly(after: [newer, older]) == ["a", "b"])
    }

    @Test func theArrowsWalkTheOptionsAndOther() {
        func next(_ from: QuestionAnswerForm.Selection?, _ by: Int) -> QuestionAnswerForm.Selection {
            QuestionSheetLogic.nextSelection(after: from, by: by, options: ["a", "b"])
        }
        #expect(next(nil, 1) == .option("a"))
        #expect(next(nil, -1) == .other)
        #expect(next(.option("a"), 1) == .option("b"))
        #expect(next(.option("b"), 1) == .other)
        #expect(next(.other, 1) == .other)
        #expect(next(.option("a"), -1) == .option("a"))
        #expect(next(.option("gone"), 1) == .option("a"))
        #expect(QuestionSheetLogic.nextSelection(after: nil, by: 1, options: []) == .other)
    }
}
