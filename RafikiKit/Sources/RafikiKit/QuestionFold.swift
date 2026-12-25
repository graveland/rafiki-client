import Foundation
import RafikiSDK

/// The one key a question has on a single server: its id, trimmed.
enum QuestionIdentity {
    static func id(of question: Rafiki_V1_Question) -> String? {
        id(question.id)
    }

    static func id(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// The open questions, folded from the WatchQuestions stream. A change is
/// applied only when its seq is higher than the copy held, and each question
/// that reaches a final state leaves a removal watermark that refuses any later
/// copy at or below it. The watermarks outlive a reconnect so a question in a
/// final state does not come back from a fresh snapshot.
public struct QuestionFold: Sendable {
    public private(set) var questions: [String: Rafiki_V1_Question]
    private var removals: [String: Int64]

    public init(held: [Rafiki_V1_Question] = []) {
        var questions: [String: Rafiki_V1_Question] = [:]
        for question in held {
            guard let id = QuestionIdentity.id(of: question), question.state == "open" else {
                continue
            }
            if let existing = questions[id], existing.seq > question.seq { continue }
            questions[id] = question
        }
        self.questions = questions
        self.removals = [:]
    }

    /// Fold one live change in. Heartbeats and the snapshot marker carry no
    /// question and change nothing.
    public mutating func apply(_ change: Rafiki_V1_QuestionChange) {
        if change.heartbeat || change.snapshotEnd { return }
        if case .removedID(let removed)? = change.change {
            guard let id = QuestionIdentity.id(removed) else { return }
            guard change.seq > floor(of: id) else { return }
            raiseRemoval(id, to: change.seq)
            questions.removeValue(forKey: id)
            return
        }
        guard case .upsert(let question)? = change.change else { return }
        guard let id = QuestionIdentity.id(of: question) else { return }
        guard change.seq > floor(of: id) else { return }
        let sequence = max(change.seq, question.seq)
        if question.state != "open" {
            raiseRemoval(id, to: sequence)
            questions.removeValue(forKey: id)
            return
        }
        if questions[id] == question { return }
        questions[id] = question
    }

    /// Replace the held view with a snapshot buffered until its end marker. A
    /// question already held at a higher seq is kept, a buffered copy at or
    /// below a removal watermark is skipped, and a question that was held and
    /// is absent from the snapshot is removed at the seq it held. When the
    /// buffer carries more than one copy of a question, the higher seq wins.
    public mutating func replace(with changes: [Rafiki_V1_QuestionChange]) {
        struct Candidate {
            var seq: Int64
            var question: Rafiki_V1_Question?
        }

        var candidates: [String: Candidate] = [:]
        for change in changes {
            if change.heartbeat || change.snapshotEnd { continue }
            if case .removedID(let removed)? = change.change {
                guard let id = QuestionIdentity.id(removed) else { continue }
                if change.seq > (candidates[id]?.seq ?? -1) {
                    candidates[id] = Candidate(seq: change.seq, question: nil)
                }
                continue
            }
            guard case .upsert(let question)? = change.change,
                let id = QuestionIdentity.id(of: question)
            else { continue }
            if change.seq > (candidates[id]?.seq ?? -1) {
                candidates[id] = Candidate(seq: change.seq, question: question)
            }
        }

        var next: [String: Rafiki_V1_Question] = [:]
        for (id, candidate) in candidates {
            if let held = questions[id] {
                if held.seq > candidate.seq {
                    next[id] = held
                    continue
                }
                if held.seq == candidate.seq {
                    if let question = candidate.question {
                        next[id] = question
                    } else {
                        next[id] = held
                    }
                    continue
                }
            }
            if candidate.seq <= (removals[id] ?? -1) { continue }
            if let question = candidate.question {
                if question.state == "open" {
                    next[id] = question
                } else {
                    raiseRemoval(id, to: max(candidate.seq, question.seq))
                }
            } else {
                raiseRemoval(id, to: candidate.seq)
            }
        }
        for (id, held) in questions where next[id] == nil {
            raiseRemoval(id, to: held.seq)
        }
        questions = next
    }

    /// Fold the record an action answered with. An open record replaces the
    /// copy held when it is at least as new and above any removal watermark; a
    /// final record removes the question and raises the watermark so a change
    /// that predates the action cannot put it back.
    public mutating func applyResult(_ question: Rafiki_V1_Question) {
        guard let id = QuestionIdentity.id(of: question) else { return }
        if question.state != "open" {
            raiseRemoval(id, to: question.seq)
            questions.removeValue(forKey: id)
            return
        }
        guard question.seq >= (questions[id]?.seq ?? -1),
            question.seq > (removals[id] ?? -1)
        else { return }
        removals.removeValue(forKey: id)
        if questions[id] != question {
            questions[id] = question
        }
    }

    /// The open questions oldest first.
    public var ordered: [Rafiki_V1_Question] {
        questions.values.sorted(by: QuestionVisibility.ordered)
    }

    private mutating func raiseRemoval(_ id: String, to seq: Int64) {
        if seq > (removals[id] ?? -1) {
            removals[id] = seq
        }
    }

    private func floor(of id: String) -> Int64 {
        max(questions[id]?.seq ?? -1, removals[id] ?? -1)
    }
}
