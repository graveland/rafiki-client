import Connect
import Foundation
import Observation
import RafikiSDK

/// Why a question action did not succeed.
public enum QuestionActionError: Error, Equatable, Sendable {
    /// The question changed; the reloaded copy is the one the server will now
    /// accept. The draft stays.
    case changed(Rafiki_V1_Question)
    /// The question was answered or withdrawn elsewhere.
    case final(Rafiki_V1_Question)
    /// The daemon may have taken the call, or the connection was lost before
    /// its answer came back.
    case uncertain(RafikiError)
    /// The daemon refused the call without taking it.
    case refused(RafikiError)
}

/// The operator's open questions: the WatchQuestions stream, folded, plus the
/// four actions that write to the daemon.
@MainActor @Observable
public final class QuestionStore {
    public private(set) var questions: [Rafiki_V1_Question]
    public private(set) var state: LinkState
    /// How many questions are awaiting the operator's answer.
    public var openCount: Int {
        questions.reduce(0) { $1.awaitingOperator ? $0 + 1 : $0 }
    }

    /// The questions that await the operator's answer, or nil while the list may be out of date.
    public var waitingIDs: Set<String>? {
        guard state == .live else { return nil }
        return Set(questions.filter(\.awaitingOperator).map(\.id))
    }

    /// Called with questions that have just become the operator's to answer.
    public var onNewlyActionable: (([Rafiki_V1_Question]) -> Void)?

    private let client: RafikiClient
    private let idle: Duration
    private var fold: QuestionFold
    private var task: Task<Void, Never>?

    public init(client: RafikiClient, held: [Rafiki_V1_Question] = []) {
        let fold = QuestionFold(held: held)
        self.client = client
        self.idle = .seconds(40)
        self.fold = fold
        self.questions = fold.ordered
        self.state = .stopped
    }

    init(client: RafikiClient, held: [Rafiki_V1_Question] = [], idle: Duration) {
        let fold = QuestionFold(held: held)
        self.client = client
        self.idle = idle
        self.fold = fold
        self.questions = fold.ordered
        self.state = .stopped
    }

    isolated deinit {
        task?.cancel()
    }

    public func start() {
        task?.cancel()
        task = nil
        state = .connecting
        let link = StoreLink(self)
        let client = self.client
        let idle = self.idle
        task = Task { @MainActor in
            await QuestionRunner.run(link: link, client: client, idle: idle)
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        state = .stopped
    }

    public func answer(
        id: String, rev: Int64, key: String, text: String
    ) async throws(QuestionActionError) {
        let response: Rafiki_V1_AnswerQuestionResponse
        do {
            response = try await QuestionCalls.answer(
                client: client, id: id, rev: rev, key: key, text: text)
        } catch {
            throw await actionFailure(error, id: id)
        }
        foldResult(response.question)
    }

    public func reply(id: String, rev: Int64, text: String) async throws(QuestionActionError) {
        let response: Rafiki_V1_ReplyQuestionResponse
        do {
            response = try await QuestionCalls.reply(
                client: client, id: id, rev: rev, text: text)
        } catch {
            throw await actionFailure(error, id: id)
        }
        foldResult(response.question)
    }

    public func withdraw(id: String, rev: Int64) async throws(QuestionActionError) {
        let response: Rafiki_V1_WithdrawQuestionResponse
        do {
            response = try await QuestionCalls.withdraw(client: client, id: id, rev: rev)
        } catch {
            throw await actionFailure(error, id: id)
        }
        foldResult(response.question)
    }

    public func acceptGroup(
        _ groupID: String, items: [Rafiki_V1_QuestionRev]
    ) async throws(QuestionActionError) {
        let response: Rafiki_V1_AnswerGroupResponse
        do {
            response = try await QuestionCalls.acceptGroup(
                client: client, groupID: groupID, items: items)
        } catch {
            throw await groupFailure(error, items: items)
        }
        for question in response.questions {
            foldResult(question)
        }
    }

    fileprivate func markLive() {
        state = .live
    }

    fileprivate func markFailed(_ error: RafikiError) {
        state = .failed(error)
    }

    fileprivate func markReconnecting(attempt: Int) {
        state = .reconnecting(attempt: attempt)
    }

    fileprivate func replace(with changes: [Rafiki_V1_QuestionChange]) {
        let before = fold.questions
        fold.replace(with: changes)
        publish(before: before)
    }

    fileprivate func apply(_ change: Rafiki_V1_QuestionChange) {
        let before = fold.questions
        fold.apply(change)
        publish(before: before)
    }

    private func publish(before: [String: Rafiki_V1_Question]) {
        questions = fold.ordered
        let fresh = QuestionAutoOpen.newlyActionable(
            before: before, after: fold.questions, now: Date())
        if !fresh.isEmpty {
            onNewlyActionable?(fresh)
        }
    }

    private func foldResult(_ question: Rafiki_V1_Question) {
        fold.applyResult(question)
        questions = fold.ordered
    }

    private func actionFailure(_ error: any Error, id: String) async -> QuestionActionError {
        if let rafiki = error as? RafikiError, Self.isStaleReason(rafiki.reason) {
            switch await reloadQuestion(id) {
            case .success(let question):
                return question.state == "open" ? .changed(question) : .final(question)
            case .failure(let failure):
                return failure
            }
        }
        return Self.classify(error)
    }

    private func groupFailure(
        _ error: any Error, items: [Rafiki_V1_QuestionRev]
    ) async -> QuestionActionError {
        guard let rafiki = error as? RafikiError, Self.isStaleReason(rafiki.reason) else {
            return Self.classify(error)
        }
        var first: Rafiki_V1_Question?
        for item in items {
            switch await reloadQuestion(item.id) {
            case .failure(let failure):
                return failure
            case .success(let question):
                if first == nil { first = question }
                if question.state != "open" { return .final(question) }
                if question.rev != item.rev { return .changed(question) }
            }
        }
        if let first {
            return .changed(first)
        }
        return .refused(rafiki)
    }

    private func reloadQuestion(
        _ id: String
    ) async -> Result<Rafiki_V1_Question, QuestionActionError> {
        do {
            let response = try await QuestionCalls.question(client: client, id: id)
            let question = response.question
            foldResult(question)
            return .success(question)
        } catch {
            return .failure(Self.classify(error))
        }
    }

    private static func isStaleReason(_ reason: String?) -> Bool {
        guard let reason else { return false }
        return reason == "question_stale" || reason == "question_not_open"
            || reason == "question_group"
    }

    private static func classify(_ error: any Error) -> QuestionActionError {
        if error is CancellationError {
            return .uncertain(
                RafikiError(.other(.canceled), message: "the call was cancelled"))
        }
        if let rafiki = error as? RafikiError {
            if rafiki.kind == .unavailable || rafiki.kind == .idle
                || rafiki.kind == .other(.deadlineExceeded)
                || rafiki.kind == .other(.canceled)
            {
                return .uncertain(rafiki)
            }
            return .refused(rafiki)
        }
        return .refused(
            RafikiError(.other(.unknown), message: error.localizedDescription))
    }
}

/// The unary calls, kept out of the main actor so their request closures are
/// not isolated to it.
private enum QuestionCalls {
    static func answer(
        client: RafikiClient, id: String, rev: Int64, key: String, text: String
    ) async throws -> Rafiki_V1_AnswerQuestionResponse {
        try await client.call { control in
            await control.answerQuestion(
                request: .with {
                    $0.id = id
                    $0.rev = rev
                    $0.key = key
                    $0.text = text
                })
        }
    }

    static func reply(
        client: RafikiClient, id: String, rev: Int64, text: String
    ) async throws -> Rafiki_V1_ReplyQuestionResponse {
        try await client.call { control in
            await control.replyQuestion(
                request: .with {
                    $0.id = id
                    $0.rev = rev
                    $0.text = text
                })
        }
    }

    static func withdraw(
        client: RafikiClient, id: String, rev: Int64
    ) async throws -> Rafiki_V1_WithdrawQuestionResponse {
        try await client.call { control in
            await control.withdrawQuestion(
                request: .with {
                    $0.id = id
                    $0.expectRev = rev
                })
        }
    }

    static func acceptGroup(
        client: RafikiClient, groupID: String, items: [Rafiki_V1_QuestionRev]
    ) async throws -> Rafiki_V1_AnswerGroupResponse {
        try await client.call { control in
            await control.answerGroup(
                request: .with {
                    $0.groupID = groupID
                    $0.items = items
                })
        }
    }

    static func question(
        client: RafikiClient, id: String
    ) async throws -> Rafiki_V1_GetQuestionResponse {
        try await client.call { control in
            await control.getQuestion(request: .with { $0.id = id })
        }
    }
}

/// The watch stream, opened outside the main actor so its request closure is
/// not isolated to it.
private enum QuestionWatch {
    static func stream(
        client: RafikiClient, idle: Duration
    ) -> AsyncThrowingStream<StreamItem<Rafiki_V1_QuestionChange>, Error> {
        client.stream(Rafiki_V1_WatchQuestionsRequest(), idle: idle) { $0.watchQuestions() }
    }
}

/// A weak link the store task holds, so the task never keeps the store alive
/// across an await.
@MainActor
private final class StoreLink {
    weak var store: QuestionStore?

    init(_ store: QuestionStore) {
        self.store = store
    }
}

@MainActor
private enum QuestionRunner {
    static func run(link: StoreLink, client: RafikiClient, idle: Duration) async {
        var backoff = Backoff(initial: .milliseconds(500), max: .seconds(30))
        while true {
            if Task.isCancelled { return }
            var buffer: [Rafiki_V1_QuestionChange] = []
            var snapshotting = true
            var failure: RafikiError?
            do {
                let stream = QuestionWatch.stream(client: client, idle: idle)
                for try await item in stream {
                    if Task.isCancelled { return }
                    guard case .message(let change) = item else { continue }
                    if change.heartbeat { continue }
                    if snapshotting {
                        if change.snapshotEnd {
                            guard let store = link.store else { return }
                            store.replace(with: buffer)
                            store.markLive()
                            snapshotting = false
                            buffer.removeAll()
                            backoff.reset()
                        } else {
                            buffer.append(change)
                        }
                    } else {
                        guard let store = link.store else { return }
                        store.apply(change)
                    }
                }
                if Task.isCancelled { return }
                failure = RafikiError(.unavailable, message: "the daemon ended the stream")
            } catch is CancellationError {
                return
            } catch let error as RafikiError {
                if Task.isCancelled { return }
                failure = error
            } catch {
                if Task.isCancelled { return }
                failure = RafikiError(.other(.unknown), message: error.localizedDescription)
            }
            if Task.isCancelled { return }
            if let failure, !Self.retryable(failure) {
                link.store?.markFailed(failure)
                return
            }
            let wait = backoff.next()
            if Task.isCancelled { return }
            link.store?.markReconnecting(attempt: backoff.failures)
            guard link.store != nil else { return }
            do {
                try await Task.sleep(for: wait)
            } catch {
                return
            }
        }
    }

    /// The watch hub drops a slow subscriber with ResourceExhausted and the
    /// stream must be reopened into a fresh snapshot. This is not a retryable
    /// rule for unary calls, so it lives only here.
    private static func retryable(_ error: RafikiError) -> Bool {
        error.isRetryable || error.kind == .other(.resourceExhausted)
    }
}
