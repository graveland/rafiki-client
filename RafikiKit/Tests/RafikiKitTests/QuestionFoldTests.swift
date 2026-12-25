import Foundation
import RafikiSDK
import SwiftProtobuf
import Testing

@testable import RafikiKit

@Suite struct QuestionFoldTests {
    private func stamp(_ seconds: Int64) -> Google_Protobuf_Timestamp {
        var value = Google_Protobuf_Timestamp()
        value.seconds = seconds
        return value
    }

    private func question(
        id: String = "q1",
        state: String = "open",
        turn: String = "operator",
        seq: Int64 = 1,
        rev: Int64 = 1,
        title: String = "Which file?",
        groupID: String = "",
        recommended: String = "",
        answerKey: String = "",
        createdAt: Int64? = nil,
        updatedAt: Int64? = nil
    ) -> Rafiki_V1_Question {
        Rafiki_V1_Question.with { value in
            value.id = id
            value.state = state
            value.turn = turn
            value.seq = seq
            value.rev = rev
            value.title = title
            value.groupID = groupID
            value.recommended = recommended
            value.answerKey = answerKey
            if let createdAt { value.createdAt = stamp(createdAt) }
            if let updatedAt { value.updatedAt = stamp(updatedAt) }
        }
    }

    private func upsert(_ question: Rafiki_V1_Question, seq: Int64? = nil)
        -> Rafiki_V1_QuestionChange
    {
        Rafiki_V1_QuestionChange.with { change in
            change.seq = seq ?? question.seq
            change.upsert = question
        }
    }

    private func removal(_ id: String = "q1", seq: Int64) -> Rafiki_V1_QuestionChange {
        Rafiki_V1_QuestionChange.with { change in
            change.seq = seq
            change.removedID = id
        }
    }

    private func snapshotEnd() -> Rafiki_V1_QuestionChange {
        Rafiki_V1_QuestionChange.with { $0.snapshotEnd = true }
    }

    private func heartbeat() -> Rafiki_V1_QuestionChange {
        Rafiki_V1_QuestionChange.with { $0.heartbeat = true }
    }

    @Test func aStaleUpsertIsIgnored() {
        var fold = QuestionFold()
        fold.apply(upsert(question(seq: 5, title: "first")))
        fold.apply(upsert(question(seq: 4, title: "stale")))
        #expect(fold.questions["q1"]?.title == "first")
    }

    @Test func aStaleRemovalIsIgnored() {
        var fold = QuestionFold()
        fold.apply(upsert(question(seq: 5)))
        fold.apply(removal(seq: 4))
        #expect(fold.questions["q1"] != nil)
    }

    @Test func aNonOpenUpsertRemovesTheHeldQuestion() {
        var fold = QuestionFold()
        fold.apply(upsert(question(seq: 5)))
        fold.apply(upsert(question(state: "answered", seq: 6)))
        #expect(fold.questions["q1"] == nil)
        fold.apply(upsert(question(seq: 5)))
        #expect(fold.questions["q1"] == nil)
    }

    @Test func aReplaceDropsAbsentQuestions() {
        var fold = QuestionFold()
        fold.apply(upsert(question(seq: 5)))
        fold.apply(upsert(question(id: "q2", seq: 3)))
        fold.replace(with: [upsert(question(id: "q2", seq: 7, title: "kept")), snapshotEnd()])

        #expect(fold.questions["q1"] == nil)
        #expect(fold.questions["q2"]?.title == "kept")
        fold.apply(upsert(question(seq: 5)))
        #expect(fold.questions["q1"] == nil)
    }

    @Test func anUpsertAfterAHigherRemovalIsIgnored() {
        var fold = QuestionFold()
        fold.apply(upsert(question(seq: 5)))
        fold.apply(removal(seq: 9))
        fold.apply(upsert(question(seq: 6, title: "late")))
        #expect(fold.questions["q1"] == nil)
    }

    @Test func aNewerUpsertAfterARemovalIsApplied() {
        var fold = QuestionFold()
        fold.apply(upsert(question(seq: 5)))
        fold.apply(removal(seq: 9))
        fold.apply(upsert(question(seq: 10, title: "new")))
        #expect(fold.questions["q1"]?.title == "new")
    }

    @Test func aSnapshotDoesNotResurrectAboveItsTombstone() {
        var fold = QuestionFold()
        fold.apply(removal(seq: 9))
        fold.replace(with: [upsert(question(seq: 3, title: "snapshot")), snapshotEnd()])
        #expect(fold.questions["q1"] == nil)

        fold.apply(upsert(question(seq: 6, title: "late")))
        #expect(fold.questions["q1"] == nil)
    }

    @Test func aSnapshotReListsAQuestionAboveItsTombstone() {
        var fold = QuestionFold()
        fold.apply(removal(seq: 9))
        fold.replace(with: [upsert(question(seq: 12, title: "asked again")), snapshotEnd()])
        #expect(fold.questions["q1"]?.title == "asked again")
    }

    @Test func aSnapshotDoesNotDowngradeAHeldQuestion() {
        var fold = QuestionFold()
        fold.apply(upsert(question(seq: 8, title: "newer")))
        fold.replace(with: [upsert(question(seq: 4, title: "older")), snapshotEnd()])
        #expect(fold.questions["q1"]?.title == "newer")
    }

    @Test func aBufferedChangeNewerThanTheHeldCopyWins() {
        var fold = QuestionFold(held: [question(seq: 3, title: "held")])
        fold.replace(with: [upsert(question(seq: 5, title: "changed")), snapshotEnd()])
        #expect(fold.questions["q1"]?.title == "changed")
    }

    @Test func theHigherSeqInsideASnapshotBufferWins() {
        var fold = QuestionFold()
        fold.replace(with: [
            upsert(question(seq: 1, title: "snapshot")),
            upsert(question(seq: 2, title: "newer")),
            snapshotEnd(),
        ])
        #expect(fold.questions["q1"]?.title == "newer")
    }

    @Test func anActionResultRemovesAClosedQuestionAndRaisesTheWatermark() {
        var fold = QuestionFold()
        fold.apply(upsert(question(seq: 5)))
        fold.applyResult(question(state: "answered", seq: 6))
        #expect(fold.questions["q1"] == nil)
        fold.apply(upsert(question(seq: 5)))
        #expect(fold.questions["q1"] == nil)
    }

    @Test func anActionResultReplacesAnOpenQuestion() {
        var fold = QuestionFold()
        fold.apply(upsert(question(seq: 5, title: "old")))
        fold.applyResult(question(seq: 7, title: "replied"))
        #expect(fold.questions["q1"]?.title == "replied")
    }

    @Test func aHeartbeatAndTheSnapshotMarkerDoNotChangeTheFold() {
        var fold = QuestionFold()
        fold.apply(upsert(question(seq: 5)))
        fold.apply(heartbeat())
        fold.apply(snapshotEnd())
        #expect(fold.questions["q1"]?.title == "Which file?")
        #expect(fold.questions.count == 1)
    }

    @Test func theHeldInitKeepsOnlyOpenQuestions() {
        let fold = QuestionFold(held: [question(seq: 1), question(id: "q2", state: "answered")])
        #expect(fold.questions.keys.sorted() == ["q1"])
    }

    @Test func orderedIsOldestFirstWithAnAbsentTimestampLast() {
        let fold = QuestionFold(held: [
            question(id: "late", seq: 1, createdAt: 100),
            question(id: "early", seq: 2, createdAt: 50),
            question(id: "none", seq: 3, createdAt: nil),
        ])
        #expect(fold.ordered.map(\.id) == ["early", "late", "none"])
    }

    @Test func orderedBreaksATimestampTieBySeqThenId() {
        let fold = QuestionFold(held: [
            question(id: "b", seq: 2, createdAt: 100),
            question(id: "a", seq: 2, createdAt: 100),
            question(id: "c", seq: 1, createdAt: 100),
        ])
        #expect(fold.ordered.map(\.id) == ["c", "a", "b"])
    }
}
