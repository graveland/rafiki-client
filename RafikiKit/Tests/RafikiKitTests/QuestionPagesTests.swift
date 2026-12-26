import Foundation
import RafikiSDK
import SwiftProtobuf
import Testing

@testable import RafikiKit

@Suite struct QuestionPagesTests {
    private func stamp(_ date: Date) -> Google_Protobuf_Timestamp {
        var value = Google_Protobuf_Timestamp()
        let seconds = date.timeIntervalSince1970
        let whole = Int64(seconds.rounded(.down))
        value.seconds = whole
        value.nanos = Int32(((seconds - Double(whole)) * 1_000_000_000).rounded())
        return value
    }

    private func at(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: seconds)
    }

    private func option(_ key: String, _ label: String) -> Rafiki_V1_QuestionOption {
        Rafiki_V1_QuestionOption.with {
            $0.key = key
            $0.label = label
        }
    }

    private func question(
        id: String,
        turn: String = "operator",
        groupID: String = "",
        recommended: String = "",
        rev: Int64 = 1,
        seq: Int64 = 1,
        createdAt: Date? = nil,
        options: [Rafiki_V1_QuestionOption] = []
    ) -> Rafiki_V1_Question {
        Rafiki_V1_Question.with { value in
            value.id = id
            value.state = "open"
            value.turn = turn
            value.groupID = groupID
            value.recommended = recommended
            value.rev = rev
            value.seq = seq
            value.options = options
            if let createdAt { value.createdAt = stamp(createdAt) }
        }
    }

    private func keys(_ questions: [Rafiki_V1_Question]) -> [String] {
        questions.map(\.id)
    }

    // MARK: - Pages

    @Test func aChatCountsAndPagesOnlyItsOwnQuestions() {
        func asked(_ by: String, _ question: Rafiki_V1_Question) -> Rafiki_V1_Question {
            var question = question
            question.askedBy = by
            return question
        }
        let questions = [
            asked("c1", question(id: "replied", turn: "asker", createdAt: at(10))),
            asked("c2", question(id: "other", createdAt: at(20))),
            asked("c1", question(id: "newer", createdAt: at(40))),
            asked("c1", question(id: "older", createdAt: at(30))),
        ]
        #expect(keys(QuestionPages.awaiting(from: "c1", in: questions)) == ["older", "newer"])
        #expect(QuestionPages.awaiting(from: "c3", in: questions).isEmpty)
        let pages = QuestionPages.pages(
            forStart: "older", in: QuestionPages.asked(by: "c1", in: questions),
            rememberedGroup: nil, current: "older")
        #expect(keys(pages) == ["older", "newer"])
        #expect(QuestionPages.asked(by: nil, in: questions).count == 4)
    }

    @Test func pagesPutTheRoundFirstThenOtherAwaitingQuestions() {
        let first = question(id: "q1", groupID: "g1", createdAt: at(10))
        let second = question(id: "q2", turn: "asker", groupID: "g1", createdAt: at(20))
        let olderOther = question(id: "q3", createdAt: at(5))
        let newerOther = question(id: "q4", createdAt: at(30))
        let waiting = question(id: "q5", turn: "asker", createdAt: at(1))

        let pages = QuestionPages.pages(
            forStart: "q1",
            in: [waiting, olderOther, second, newerOther, first],
            rememberedGroup: nil,
            current: "q1"
        )

        #expect(keys(pages) == ["q1", "q2", "q3", "q4"])
    }

    @Test func theRememberedGroupKeepsTheRoundAfterTheStartQuestionLeaves() {
        let second = question(id: "q2", turn: "asker", groupID: "g1", createdAt: at(20))
        let other = question(id: "q3", createdAt: at(30))

        let kept = QuestionPages.pages(
            forStart: "q1",
            in: [other, second],
            rememberedGroup: "g1",
            current: "q3"
        )
        #expect(keys(kept) == ["q2", "q3"])

        let forgotten = QuestionPages.pages(
            forStart: "q1",
            in: [other, second],
            rememberedGroup: nil,
            current: "q3"
        )
        #expect(keys(forgotten) == ["q3"])
    }

    @Test func anchorGroupIsTheRememberedOrTheStartsGroup() {
        let grouped = question(id: "q1", groupID: " g1 ")
        let ungrouped = question(id: "q2")

        #expect(
            QuestionPages.anchorGroup(forStart: " q1 ", in: [grouped], remembered: nil) == "g1")
        #expect(QuestionPages.anchorGroup(forStart: "q1", in: [], remembered: " g1 ") == "g1")
        #expect(QuestionPages.anchorGroup(forStart: "q1", in: [grouped], remembered: " ") == "g1")
        #expect(QuestionPages.anchorGroup(forStart: "q2", in: [ungrouped], remembered: nil) == nil)
        #expect(QuestionPages.anchorGroup(forStart: "gone", in: [grouped], remembered: nil) == nil)
    }

    @Test func anUngroupedStartIsARoundOfOneThenOtherAwaiting() {
        let start = question(id: "q1", createdAt: at(50))
        let other = question(id: "q2", createdAt: at(10))
        let waiting = question(id: "q3", turn: "asker", createdAt: at(1))

        let pages = QuestionPages.pages(
            forStart: "q1",
            in: [waiting, other, start],
            rememberedGroup: nil,
            current: "q1"
        )

        #expect(keys(pages) == ["q1", "q2"])
    }

    @Test func aMissingStartFallsBackToTheAwaitingQuestionsOrAllOfThem() {
        let other = question(id: "q2", createdAt: at(10))
        let waiting = question(id: "q3", turn: "asker", createdAt: at(1))

        let awaiting = QuestionPages.pages(
            forStart: "gone",
            in: [waiting, other],
            rememberedGroup: nil,
            current: "gone"
        )
        #expect(keys(awaiting) == ["q2"])

        let allWaiting = QuestionPages.pages(
            forStart: "gone",
            in: [waiting],
            rememberedGroup: nil,
            current: "gone"
        )
        #expect(keys(allWaiting) == ["q3"])
        #expect(QuestionPages.pages(forStart: "gone", in: [], rememberedGroup: nil, current: "gone").isEmpty)
    }

    @Test func replyOnASecondAwaitingQuestionStaysOnThePage() {
        let first = question(id: "q1", createdAt: at(10))
        let second = question(id: "q2", createdAt: at(20))
        let before = QuestionPages.pages(
            forStart: "q1",
            in: [first, second],
            rememberedGroup: nil,
            current: "q2"
        )
        #expect(keys(before) == ["q1", "q2"])

        var replied = second
        replied.turn = "asker"
        let after = QuestionPages.pages(
            forStart: "q1",
            in: [first, replied],
            rememberedGroup: nil,
            current: "q2"
        )
        #expect(keys(after) == ["q1", "q2"])
        #expect(
            QuestionPages.closedElsewhere(
                current: "q2",
                in: [first, replied],
                wasShown: true,
                isLive: true
            ) == false)

        let movedAway = QuestionPages.pages(
            forStart: "q1",
            in: [first, replied],
            rememberedGroup: nil,
            current: "q1"
        )
        #expect(keys(movedAway) == ["q1"])
    }

    // MARK: - Departure

    @Test func closedElsewhereIsAboutTheStoreNotTheTurn() {
        let stillOpen = question(id: "q1", turn: "asker")
        let other = question(id: "q2")

        #expect(
            QuestionPages.closedElsewhere(
                current: "q1", in: [stillOpen], wasShown: true, isLive: true
            ) == false)
        #expect(
            QuestionPages.closedElsewhere(
                current: "q1", in: [stillOpen], wasShown: true, isLive: false
            ) == false)
        #expect(
            QuestionPages.closedElsewhere(
                current: "q1", in: [], wasShown: true, isLive: true
            ))
        #expect(
            QuestionPages.closedElsewhere(
                current: "q1", in: [other], wasShown: true, isLive: false
            ))
        #expect(
            QuestionPages.closedElsewhere(
                current: "q1", in: [], wasShown: true, isLive: false
            ) == false)
        #expect(
            QuestionPages.closedElsewhere(
                current: "q1", in: [], wasShown: false, isLive: true
            ) == false)
        #expect(
            QuestionPages.closedElsewhere(
                current: "  ", in: [], wasShown: true, isLive: true
            ) == false)
    }

    // MARK: - Following a page

    @Test func landingGoesToTheNextOperatorPageWhenItSurvives() {
        let first = question(id: "a", createdAt: at(1))
        let waiting = question(id: "b", turn: "asker", createdAt: at(2))
        let second = question(id: "c", createdAt: at(3))
        let last = question(id: "d", createdAt: at(4))
        let before = [first, waiting, second, last]

        #expect(QuestionPages.landing(after: "a", before: before, after: [waiting, second, last]) == "c")
        #expect(QuestionPages.landing(after: "c", before: before, after: [first, waiting, last]) == "d")
    }

    @Test func landingFallsBackToTheFirstOtherAwaitingPage() {
        let first = question(id: "a", createdAt: at(1))
        let waiting = question(id: "b", turn: "asker", createdAt: at(2))
        let second = question(id: "c", createdAt: at(3))
        let last = question(id: "d", createdAt: at(4))

        #expect(QuestionPages.landing(after: "a", before: [first, second, last], after: [last]) == "d")
        #expect(QuestionPages.landing(after: "a", before: [first, second], after: [first, last]) == "d")
        #expect(QuestionPages.landing(after: "a", before: [first, second], after: [waiting]) == nil)
        #expect(QuestionPages.landing(after: "a", before: [first, second], after: []) == nil)
    }

    @Test func landingAfterARoundAcceptSkipsTheAnsweredRound() {
        let first = question(id: "q1", groupID: "g1", createdAt: at(1))
        let second = question(id: "q2", groupID: "g1", createdAt: at(2))
        let third = question(id: "q3", groupID: "g1", createdAt: at(3))
        let other = question(id: "q4", createdAt: at(4))
        let before = QuestionPages.pages(
            forStart: "q1",
            in: [first, second, third, other],
            rememberedGroup: nil,
            current: "q2"
        )

        #expect(keys(before) == ["q1", "q2", "q3", "q4"])
        #expect(QuestionPages.landing(after: "q2", before: before, after: [other]) == "q4")
    }

    @Test func aQuestionClosedElsewhereGivesWayToTheNextOne() {
        let first = question(id: "q1", createdAt: at(10))
        let second = question(id: "q2", createdAt: at(20))
        let replied = question(id: "q3", turn: "asker", createdAt: at(30))
        #expect(
            QuestionPages.departure(
                of: "q1", before: [first, second], after: [second], hasTypedText: false)
                == .show("q2"))
        #expect(
            QuestionPages.departure(
                of: "q2", before: [first, second], after: [first], hasTypedText: false)
                == .show("q1"))
        #expect(
            QuestionPages.departure(of: "q1", before: [first], after: [], hasTypedText: false)
                == .close)
        #expect(
            QuestionPages.departure(
                of: "q1", before: [first, replied], after: [replied], hasTypedText: false)
                == .close)
        #expect(
            QuestionPages.departure(
                of: "q1", before: [first, second], after: [second], hasTypedText: true) == .stay)
    }

    @Test func nextAfterClosedOffersTheFirstAwaitingPageElseTheFirst() {
        let waiting = question(id: "q2", turn: "asker", createdAt: at(1))
        let awaiting = question(id: "q3", createdAt: at(2))

        #expect(QuestionPages.nextAfterClosed("gone", in: [waiting, awaiting]) == "q3")
        #expect(QuestionPages.nextAfterClosed("gone", in: [waiting]) == "q2")
        #expect(QuestionPages.nextAfterClosed("gone", in: []) == nil)
    }

    // MARK: - Queue

    @Test func queueOrderPutsTheOperatorsTurnFirstOldestFirst() {
        let newerAwaiting = question(id: "a", createdAt: at(20))
        let olderAwaiting = question(id: "b", createdAt: at(10))
        let newerWaiting = question(id: "c", turn: "asker", createdAt: at(5))
        let olderWaiting = question(id: "d", turn: "asker", createdAt: at(1))

        #expect(
            keys(QuestionPages.queueOrder([newerAwaiting, newerWaiting, olderAwaiting, olderWaiting]))
                == ["b", "a", "d", "c"])
    }

    // MARK: - Round accept

    @Test func roundAcceptTakesRevisionsFromTheMap() {
        let first = question(id: "q1", groupID: "g1", rev: 2)
        let second = question(id: "q2", groupID: "g1", rev: 5)

        let accept = QuestionRoundAccept(round: [first, second], revisions: ["q1": 7])
        #expect(accept?.items.map { "\($0.id)@\($0.rev)" } == ["q1@7", "q2@5"])
        #expect(accept?.revisions == ["q1": 7, "q2": 5])
        #expect(accept?.ids == ["q1", "q2"])

        let plain = QuestionRoundAccept(round: [first, second])
        #expect(plain?.items.map { "\($0.id)@\($0.rev)" } == ["q1@2", "q2@5"])
        #expect(plain?.revisions == ["q1": 2, "q2": 5])
        #expect(QuestionRoundAccept(round: [question(id: "q1")], revisions: ["q1": 7]) == nil)
    }

    @Test func draftAcceptUsesEachMembersDraftRevision() {
        let first = question(id: "q1", groupID: "g1", rev: 2, options: [option("a", "First")])
        let second = question(id: "q2", groupID: "g1", rev: 5, options: [option("a", "First")])
        var draft = QuestionDraft(question: first)
        draft.apply(stale: question(id: "q1", groupID: "g1", rev: 9, options: [option("a", "First")]))

        let accept = QuestionRoundAccept.draftAccept(round: [first, second], drafts: ["q1": draft])
        #expect(accept?.items.map { "\($0.id)@\($0.rev)" } == ["q1@9", "q2@5"])
        #expect(accept?.revisions == ["q1": 9, "q2": 5])

        let undrafted = QuestionRoundAccept.draftAccept(round: [first, second], drafts: [:])
        #expect(undrafted?.revisions == ["q1": 2, "q2": 5])
    }

    @Test func aFreshRecommendationDraftIsUntouched() {
        let question = question(
            id: "q1",
            groupID: "g1",
            recommended: "a",
            options: [option("a", "First"), option("b", "Second")]
        )
        #expect(!QuestionRoundAcceptance.isTouched(QuestionDraft(question: question), for: question))
    }

    @Test func aPickOtherThanTheRecommendationTouchesTheDraft() {
        let question = question(
            id: "q1",
            groupID: "g1",
            recommended: "a",
            options: [option("a", "First"), option("b", "Second")]
        )
        var draft = QuestionDraft(question: question)
        draft.choose(.option("b"))
        #expect(QuestionRoundAcceptance.isTouched(draft, for: question))
        draft.choose(.option("a"))
        #expect(!QuestionRoundAcceptance.isTouched(draft, for: question))
        draft.choose(nil)
        #expect(QuestionRoundAcceptance.isTouched(draft, for: question))
    }

    @Test func aCommentOrOtherTextTouchesTheDraft() {
        let question = question(
            id: "q1",
            groupID: "g1",
            recommended: "a",
            options: [option("a", "First")]
        )
        var draft = QuestionDraft(question: question)
        draft.comment = "  \n "
        #expect(!QuestionRoundAcceptance.isTouched(draft, for: question))
        draft.comment = "prefer the first"
        #expect(QuestionRoundAcceptance.isTouched(draft, for: question))
        draft.comment = ""
        draft.otherText = "   "
        #expect(!QuestionRoundAcceptance.isTouched(draft, for: question))
        draft.otherText = "port 8080"
        #expect(QuestionRoundAcceptance.isTouched(draft, for: question))
    }

    @Test func aTouchedMemberHidesTheRoundAccept() {
        let first = question(
            id: "q1",
            groupID: "g1",
            recommended: "a",
            options: [option("a", "First"), option("b", "Second")]
        )
        let second = question(
            id: "q2",
            groupID: "g1",
            recommended: "a",
            options: [option("a", "First")]
        )
        let clean = [
            "q1": QuestionDraft(question: first),
            "q2": QuestionDraft(question: second),
        ]
        #expect(QuestionRoundAcceptance.canAcceptRecommended([first, second], drafts: clean))
        #expect(QuestionRoundAcceptance.canOfferAccept([first, second], drafts: clean))
        #expect(
            QuestionRoundAcceptance.canAcceptRecommended([first, second], drafts: ["q1": clean["q1"]!]))

        var commented = QuestionDraft(question: first)
        commented.comment = "note"
        #expect(
            !QuestionRoundAcceptance.canAcceptRecommended(
                [first, second], drafts: ["q1": commented, "q2": clean["q2"]!]))
        var picked = QuestionDraft(question: first)
        picked.choose(.option("b"))
        #expect(!QuestionRoundAcceptance.canOfferAccept([first, second], drafts: ["q1": picked]))
        var other = QuestionDraft(question: first)
        other.otherText = "mine"
        #expect(!QuestionRoundAcceptance.canOfferAccept([first, second], drafts: ["q1": other]))

        let ungrouped = question(
            id: "q3",
            recommended: "a",
            options: [option("a", "First")]
        )
        #expect(QuestionVisibility.canAcceptRecommended([ungrouped]))
        #expect(!QuestionRoundAcceptance.canOfferAccept([ungrouped], drafts: [:]))

        let waiting = question(
            id: "q4",
            turn: "asker",
            groupID: "g1",
            recommended: "a",
            options: [option("a", "First")]
        )
        #expect(!QuestionRoundAcceptance.canOfferAccept([first, waiting], drafts: clean))
    }

    // MARK: - Typed text

    @Test func theDiscardConfirmationNamesWhatIsLost() {
        #expect(QuestionTypedText.discardTitle == "Discard typed text?")
        #expect(QuestionTypedText.discardMessage.contains("discarded"))
    }

    @Test func typedTextIsAnyDraftFieldOrReply() {
        let question = question(id: "q1")
        let empty = QuestionDraft(question: question)
        #expect(!QuestionTypedText.hasAny(drafts: ["q1": empty], replies: [:]))

        var comment = empty
        comment.comment = "  typed  "
        #expect(QuestionTypedText.hasAny(drafts: ["q1": comment], replies: [:]))

        var other = empty
        other.otherText = "mine"
        #expect(QuestionTypedText.hasAny(drafts: ["q1": other], replies: [:]))

        #expect(QuestionTypedText.hasAny(drafts: ["q1": empty], replies: ["q1": "reply"]))
        #expect(!QuestionTypedText.hasAny(drafts: ["q1": empty], replies: ["q1": " \n "]))
        #expect(QuestionTypedText.hasText("x"))
        #expect(!QuestionTypedText.hasText(" \n "))
    }

    @Test func typedTextPartsBelongToTheirQuestion() {
        let question = question(id: "q1")
        var draft = QuestionDraft(question: question)
        draft.comment = "comment"
        draft.otherText = "other"
        let drafts = ["q1": draft]
        let replies = ["q1": "reply", "q2": "someone else"]

        #expect(
            QuestionTypedText.parts(drafts: drafts, replies: replies, question: " q1 ") == [
                "comment", "other", "reply",
            ])
        #expect(
            QuestionTypedText.parts(drafts: drafts, replies: replies, question: "q2") == [
                "someone else"
            ])
        #expect(QuestionTypedText.parts(drafts: drafts, replies: replies, question: "q3").isEmpty)
        #expect(QuestionTypedText.parts(drafts: drafts, replies: replies, question: " ").isEmpty)
    }

    @Test func aSentAnswerLeavesNoTextBehind() {
        var draft = QuestionDraft(question: question(id: "q1", options: [option("a", "First")]))
        draft.comment = "sent"
        draft.otherText = "sent too"
        draft.clearSentAnswer()
        #expect(!QuestionTypedText.hasAny(drafts: ["q1": draft], replies: [:]))
    }
}
