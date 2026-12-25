import Foundation
import RafikiSDK
import SwiftProtobuf
import Testing

@testable import RafikiKit

@Suite struct MenuRulesTests {
    private func stamp(_ date: Date) -> Google_Protobuf_Timestamp {
        var value = Google_Protobuf_Timestamp()
        let seconds = date.timeIntervalSince1970
        let whole = Int64(seconds.rounded(.down))
        value.seconds = whole
        value.nanos = Int32(((seconds - Double(whole)) * 1_000_000_000).rounded())
        return value
    }

    private func question(
        id: String,
        turn: String = "operator",
        seq: Int64 = 1,
        createdAt: Date? = nil
    ) -> Rafiki_V1_Question {
        Rafiki_V1_Question.with { value in
            value.id = id
            value.state = "open"
            value.turn = turn
            value.seq = seq
            value.rev = 1
            value.title = id
            if let createdAt { value.createdAt = stamp(createdAt) }
        }
    }

    private func moment(_ offset: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + offset)
    }

    @Test func theMenuListsTheOldestFiveAwaitingQuestions() {
        let questions = [
            question(id: "q7", createdAt: moment(100)),
            question(id: "q2", createdAt: moment(20)),
            question(id: "q5", turn: "agent", createdAt: moment(10)),
            question(id: "q1", createdAt: moment(10)),
            question(id: "q4", createdAt: moment(40)),
            question(id: "q6", createdAt: moment(60)),
            question(id: "q3", createdAt: moment(30)),
        ]
        #expect(
            QuestionMenu.awaitingQuestions(questions).map(\.id) == ["q1", "q2", "q3", "q4", "q6"])
    }

    @Test func noAwaitedQuestionsGiveAnEmptyMenu() {
        let questions = [question(id: "q1", turn: "agent")]
        #expect(QuestionMenu.awaitingQuestions(questions).isEmpty)
    }

    @Test func nextMovesToTheNextAwaitedQuestion() {
        let questions = [
            question(id: "q1", createdAt: moment(10)),
            question(id: "q2", turn: "agent", createdAt: moment(20)),
            question(id: "q3", createdAt: moment(30)),
            question(id: "q4", createdAt: moment(40)),
        ]
        #expect(QuestionMenu.next(after: "q1", in: questions)?.id == "q3")
        #expect(QuestionMenu.next(after: "q3", in: questions)?.id == "q4")
        #expect(QuestionMenu.next(after: "q4", in: questions)?.id == "q1")
        #expect(QuestionMenu.next(after: "q2", in: questions)?.id == "q1")
        #expect(QuestionMenu.next(after: nil, in: questions)?.id == "q1")
    }

    @Test func nextIsEmptyWhenNothingElseAwaits() {
        let only = [question(id: "q1")]
        #expect(QuestionMenu.next(after: "q1", in: only) == nil)
        #expect(QuestionMenu.next(after: nil, in: only)?.id == "q1")
        #expect(QuestionMenu.next(after: nil, in: []) == nil)
        #expect(QuestionMenu.next(after: "q1", in: [question(id: "q2", turn: "agent")]) == nil)
    }
}
