import Foundation
import RafikiSDK
import SwiftProtobuf
import Testing

@testable import RafikiKit

@Suite struct QuestionAlertsTests {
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
        createdAt: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) -> Rafiki_V1_Question {
        Rafiki_V1_Question.with { value in
            value.id = id
            value.state = "open"
            value.turn = turn
            value.seq = 1
            value.rev = 1
            value.title = "Which file?"
            value.createdAt = stamp(createdAt)
        }
    }

    @Test func aReplyIsNewOnlyAfterTheOperatorWrote() {
        var value = question(id: "q1")
        func add(_ author: String, _ kind: String, _ text: String) {
            value.events.append(
                .with {
                    $0.seq = Int64(value.events.count + 1)
                    $0.authorKind = author
                    $0.kind = kind
                    $0.text = text
                })
        }
        add("asker", "create", "")
        add("asker", "reply", "an addition")
        #expect(value.newReply == nil)
        add("operator", "reply", "how long?")
        #expect(value.newReply == nil)
        add("asker", "reply", "4 minutes")
        add("asker", "reply", "with a lock")
        #expect(value.newReply == "4 minutes\nwith a lock")
        add("operator", "reply", "and without?")
        add("asker", "edit", "")
        #expect(value.newReply == nil)
    }

    @Test func aPopupOpensForTheOldestFreshQuestion() {
        var planner = QuestionAlertPlanner()
        let first = question(id: "q1")
        let second = question(id: "q2")
        let plan = planner.plan(
            fresh: [first, second], current: [first, second], onScreenID: nil,
            notifications: false, popup: true)
        #expect(plan.popupID == "q1")
        #expect(plan.post.isEmpty)
        #expect(plan.withdraw.isEmpty)
    }

    @Test func aPopupWaitsWhileAQuestionIsOnScreen() {
        var planner = QuestionAlertPlanner()
        let shown = question(id: "q1")
        let fresh = question(id: "q2")
        let plan = planner.plan(
            fresh: [fresh], current: [shown, fresh], onScreenID: "q1",
            notifications: true, popup: true)
        #expect(plan.popupID == nil)
        #expect(plan.post.map(\.id) == ["q2"])
    }

    @Test func notificationsPostOncePerFreshQuestion() {
        var planner = QuestionAlertPlanner()
        let first = question(id: "q1")
        let second = question(id: "q2")
        let plan = planner.plan(
            fresh: [first, second], current: [first, second], onScreenID: nil,
            notifications: true, popup: false)
        #expect(plan.popupID == nil)
        #expect(plan.post.map(\.id) == ["q1", "q2"])
        #expect(planner.posted == ["q1", "q2"])
    }

    @Test func thePoppedQuestionIsNotAlsoPosted() {
        var planner = QuestionAlertPlanner()
        let first = question(id: "q1")
        let second = question(id: "q2")
        let plan = planner.plan(
            fresh: [first, second], current: [first, second], onScreenID: nil,
            notifications: true, popup: true)
        #expect(plan.popupID == "q1")
        #expect(plan.post.map(\.id) == ["q2"])
        #expect(planner.posted == ["q2"])
    }

    @Test func aQuestionOnScreenIsNotPosted() {
        var planner = QuestionAlertPlanner()
        let shown = question(id: "q1")
        let plan = planner.plan(
            fresh: [shown], current: [shown], onScreenID: "q1",
            notifications: true, popup: true)
        #expect(plan.popupID == nil)
        #expect(plan.post.isEmpty)
        #expect(planner.posted.isEmpty)
    }

    @Test func notificationsOffPostsNothing() {
        var planner = QuestionAlertPlanner()
        let fresh = question(id: "q1")
        let plan = planner.plan(
            fresh: [fresh], current: [fresh], onScreenID: nil,
            notifications: false, popup: false)
        #expect(plan.post.isEmpty)
        #expect(planner.posted.isEmpty)
    }

    @Test func aQuestionThatLeavesTheStoreWithdrawsItsNotification() {
        var planner = QuestionAlertPlanner()
        let first = question(id: "q1")
        let second = question(id: "q2")
        _ = planner.plan(
            fresh: [first, second], current: [first, second], onScreenID: nil,
            notifications: true, popup: false)
        let plan = planner.plan(
            fresh: [], current: [second], onScreenID: nil,
            notifications: true, popup: true)
        #expect(plan.withdraw == ["q1"])
        #expect(plan.popupID == nil)
        #expect(planner.posted == ["q2"])
    }

    @Test func aQuestionLeavingWithdrawsEvenWithNotificationsOff() {
        var planner = QuestionAlertPlanner()
        let fresh = question(id: "q1")
        _ = planner.plan(
            fresh: [fresh], current: [fresh], onScreenID: nil,
            notifications: true, popup: false)
        let plan = planner.plan(
            fresh: [], current: [], onScreenID: nil,
            notifications: false, popup: false)
        #expect(plan.withdraw == ["q1"])
        #expect(planner.posted.isEmpty)
    }

    @Test func forgettingEveryNotificationWithdrawsThemAll() {
        var planner = QuestionAlertPlanner()
        let first = question(id: "q1")
        let second = question(id: "q2")
        _ = planner.plan(
            fresh: [first, second], current: [first, second], onScreenID: nil,
            notifications: true, popup: false)
        #expect(planner.forgetAll() == ["q1", "q2"])
        #expect(planner.posted.isEmpty)
        #expect(planner.forgetAll().isEmpty)
    }

    @Test func aClickOnAnOpenQuestionOpensIt() {
        let first = question(id: "q1")
        let second = question(id: "q2")
        #expect(QuestionAlerts.openResult(for: " q2 ", in: [first, second]) == .open("q2"))
    }

    @Test func aClickOnAGoneQuestionReportsIt() {
        let first = question(id: "q1")
        #expect(QuestionAlerts.openResult(for: "q2", in: [first]) == .gone)
        #expect(QuestionAlerts.openResult(for: "  ", in: [first]) == .gone)
        #expect(QuestionAlerts.openResult(for: "q1", in: []) == .gone)
        #expect(!QuestionAlerts.goneMessage.isEmpty)
    }
}
