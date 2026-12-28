#if os(macOS)
    import Foundation
    import os
    import RafikiKit
    import RafikiPush
    import RafikiSDK
    import UserNotifications

    /// The notification operations `QuestionNotifier` needs, so the system center
    /// sits behind a small seam.
    @MainActor
    protocol QuestionNotificationBacking: AnyObject {
        func setClickHandler(_ handler: ((String) -> Void)?)
        func requestAuthorization() async -> Bool
        func deliver(identifier: String, title: String, body: String)
        func removeDelivered(identifiers: [String])
    }

    /// Local notifications for questions that need the operator. Every question
    /// post uses the question id as its identifier, so a click carries the id back
    /// and a withdrawn question takes its notification away.
    @MainActor
    final class QuestionNotifier {
        static let shared = QuestionNotifier()

        /// The question currently on screen, if any. That question is not posted.
        var onScreenQuestion: () -> String? = { nil }

        /// Receives the question id when the user clicks a notification.
        var onOpen: ((String) -> Void)? {
            didSet {
                guard let onOpen, let pending = pendingOpen else { return }
                pendingOpen = nil
                onOpen(pending)
            }
        }

        private let center: any QuestionNotificationBacking
        private var authorization: Task<Bool, Never>?
        private var pendingOpen: String?
        private var pendingPosts: Set<String> = []

        init(center: (any QuestionNotificationBacking)? = nil) {
            let center = center ?? SystemQuestionNotifications()
            self.center = center
            center.setClickHandler { [weak self] id in
                self?.handleOpen(id)
            }
        }

        /// Posts one question: the asker as the title, the question's title and
        /// the agent's new reply as the body, and the id as the identifier. It asks for notification permission
        /// the first time there is something to post. A question already on screen
        /// is not posted.
        func post(_ question: Rafiki_V1_Question) {
            let id = question.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty else { return }
            guard onScreenQuestion() != id else { return }
            post(
                id: id, title: QuestionDisplay.askedByName(question),
                body: [QuestionDisplay.title(question), PushText.plain(question.newReply ?? "")]
                    .filter { !$0.isEmpty }.joined(separator: "\n"))
        }

        /// Posts anything else under an identifier that a click carries back. `posted` is called
        /// when macOS took it, which it does not when the person turned notifications off.
        func post(id: String, title: String, body: String, posted: (() -> Void)? = nil) {
            pendingPosts.insert(id)
            Task { [weak self] in
                guard let self else { return }
                let granted = await self.authorize()
                guard granted else {
                    self.pendingPosts.remove(id)
                    return
                }
                guard self.pendingPosts.remove(id) != nil else { return }
                guard self.onScreenQuestion() != id else { return }
                self.center.deliver(identifier: id, title: title, body: body)
                posted?()
            }
        }

        /// Removes the delivered notifications with these question ids.
        func withdraw(ids: [String]) {
            let cleaned =
                ids
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !cleaned.isEmpty else { return }
            pendingPosts.subtract(cleaned)
            center.removeDelivered(identifiers: cleaned)
        }

        private func authorize() async -> Bool {
            if let authorization { return await authorization.value }
            let center = self.center
            let task = Task { await center.requestAuthorization() }
            authorization = task
            return await task.value
        }

        private func handleOpen(_ id: String) {
            if let onOpen {
                onOpen(id)
            } else {
                pendingOpen = id
            }
        }
    }

    /// `UNUserNotificationCenter` as the notifier's backing. It presents while the
    /// app is in front as well as behind, and reports a click on a notification.
    @MainActor
    final class SystemQuestionNotifications: NSObject, QuestionNotificationBacking,
        UNUserNotificationCenterDelegate
    {
        nonisolated private static let log = Logger(
            subsystem: "dev.graveland.rafiki", category: "notifications")

        private let center = UNUserNotificationCenter.current()
        private var clickHandler: ((String) -> Void)?

        override init() {
            super.init()
            center.delegate = self
        }

        func setClickHandler(_ handler: ((String) -> Void)?) {
            clickHandler = handler
        }

        func requestAuthorization() async -> Bool {
            do {
                return try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                Self.log.error("notification permission request failed: \(error.localizedDescription)")
                return false
            }
        }

        func deliver(identifier: String, title: String, body: String) {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
            center.add(request) { error in
                if let error {
                    Self.log.error("notification delivery failed: \(error.localizedDescription)")
                }
            }
        }

        func removeDelivered(identifiers: [String]) {
            center.removeDeliveredNotifications(withIdentifiers: identifiers)
        }

        nonisolated func userNotificationCenter(
            _ center: UNUserNotificationCenter, willPresent notification: UNNotification
        ) async -> UNNotificationPresentationOptions {
            [.banner, .sound]
        }

        nonisolated func userNotificationCenter(
            _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
        ) async {
            guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
            let id = response.notification.request.identifier
            await MainActor.run { [weak self] in
                self?.clickHandler?(id)
            }
        }
    }
#endif
