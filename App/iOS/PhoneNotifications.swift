#if os(iOS)
    import RafikiKit
    import RafikiPush
    import UIKit
    import UserNotifications

    /// Receives what iOS tells only the delegate of the application.
    final class PhoneDelegate: NSObject, UIApplicationDelegate {
        func application(
            _ application: UIApplication,
            didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?
        ) -> Bool {
            // Before this returns, or a tap that started the app is lost.
            UNUserNotificationCenter.current().delegate = PhoneNotifications.shared
            return true
        }

        func application(
            _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data
        ) {
            PhoneNotifications.shared.registered(
                .success(token.map { String(format: "%02x", $0) }.joined()))
        }

        func application(
            _ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error
        ) {
            PhoneNotifications.shared.registered(.failure(error))
        }

        func application(
            _ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]
        ) async -> UIBackgroundFetchResult {
            await PhoneNotifications.shared.receivedInBackground(userInfo)
        }
    }

    /// iOS and the app around `PushPhone`: the push token, arriving pushes, taps, and the
    /// notifications of questions that no longer wait.
    @MainActor
    final class PhoneNotifications: NSObject, PushSystem {
        static let shared = PhoneNotifications()

        /// Nil when the build names no relay.
        private(set) var phone: PushPhone?

        private weak var model: AppModel?
        private let permits = KeychainPushPermits()
        private var tokenWaiters: [CheckedContinuation<String, any Error>] = []
        private var tokenRequest = 0
        /// Tapped before there was a model to open it.
        private var pendingTarget: PushNotifications.Target?

        /// The push that arrived last while the app was open.
        private var lastArrived: String?

        private struct TokenTimeout: LocalizedError {
            var errorDescription: String? { "Apple's push service cannot be reached." }
        }

        private override init() {
            super.init()
            let relay = Bundle.main.object(forInfoDictionaryKey: "PushRelayURL") as? String
            guard let relay = relay.flatMap(URL.init(string:)), relay.host() != nil else { return }
            #if targetEnvironment(simulator)
                let attester = SimulatorAttester()
            #else
                let attester = AppAttester()
            #endif
            phone = PushPhone(
                relay: relay, attester: attester, permits: permits, system: self,
                phoneName: UIDevice.current.name)
        }

        func connect(_ model: AppModel) {
            self.model = model
            watchQuestions()
            if let target = pendingTarget {
                pendingTarget = nil
                open(target)
            }
        }

        // MARK: - PushSystem

        func authorize() async -> Bool {
            (try? await UNUserNotificationCenter.current()
                .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }

        func token() async throws -> String {
            try await withCheckedThrowingContinuation { waiter in
                tokenWaiters.append(waiter)
                tokenRequest += 1
                let request = tokenRequest
                UIApplication.shared.registerForRemoteNotifications()
                // iOS says nothing for as long as it has no connection to Apple.
                Task {
                    try? await Task.sleep(for: .seconds(30))
                    if request == tokenRequest { registered(.failure(TokenTimeout())) }
                }
            }
        }

        fileprivate func registered(_ result: Result<String, any Error>) {
            let waiters = tokenWaiters
            tokenWaiters = []
            for waiter in waiters { waiter.resume(with: result) }
        }

        func clearNumber() {
            UNUserNotificationCenter.current().setBadgeCount(0)
        }

        /// Whether the person turned notifications off in the Settings app.
        func isDenied() async -> Bool {
            await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
        }

        // MARK: - Arriving

        fileprivate func receivedInBackground(
            _ userInfo: [AnyHashable: Any]
        ) async -> UIBackgroundFetchResult {
            guard let permits = try? permits.permits(),
                let (message, permit) = PushNotifications.open(userInfo, permits: permits),
                message.kind == .closed
            else { return .noData }
            let closed = Set(message.closed)
            await PushNotifications.remove(server: permit.server) { closed.contains($0) }
            return .newData
        }

        private func open(_ target: PushNotifications.Target) {
            guard let model else {
                pendingTarget = target
                return
            }
            Task {
                switch target.place {
                case .question(let id): await model.openQuestion(id, on: target.server)
                case .agent(let id): await model.openAgent(id, on: target.server)
                case .proposal(let id): await model.openProposal(id, on: target.server)
                }
            }
        }

        /// Corrects the number and takes away the notifications of what no longer waits, while the
        /// app is open. In the background the server tells it, which iOS allows only a few times an
        /// hour.
        private func watchQuestions() {
            guard let model else { return }
            let (waiting, number, proposals, notices) = withObservationTracking {
                (
                    model.servers.servers.compactMap { server in
                        model.waitingQuestions(on: server.id).map { (server.id, $0) }
                    },
                    phone.flatMap { phone in phone.number { model.phoneNumber(on: $0, phone) } },
                    model.waitingProposals,
                    model.openNotices
                )
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in self?.watchQuestions() }
            }
            guard phone != nil else { return }
            if let (server, ids, readAt) = proposals {
                Task {
                    // The list may be older than a proposal that came while the app was closed.
                    await PushNotifications.remove(server: server, kinds: [.memory], before: readAt) {
                        !ids.contains($0)
                    }
                }
            }
            if let (server, ids) = notices {
                Task {
                    await PushNotifications.remove(server: server, kinds: [.notice, .trouble, .result]) {
                        !ids.contains($0)
                    }
                }
            }
            // Apple does not keep a number for a phone that is off.
            if let number { UNUserNotificationCenter.current().setBadgeCount(number) }
            Task {
                for (server, ids) in waiting {
                    await PushNotifications.remove(server: server, kinds: [.question]) { !ids.contains($0) }
                }
            }
        }
    }

    /// On the main actor to the end: UIKit stops the app when it is told on another thread that a
    /// notification was handled.
    extension PhoneNotifications: @preconcurrency UNUserNotificationCenterDelegate {
        func userNotificationCenter(
            _ center: UNUserNotificationCenter, willPresent notification: UNNotification
        ) async -> UNNotificationPresentationOptions {
            let info = notification.request.content.userInfo
            return arrived(
                mark: PushNotifications.mark(of: info), code: PushNotifications.code(in: info),
                target: PushNotifications.target(info))
        }

        func userNotificationCenter(
            _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
        ) async {
            guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
                let target = PushNotifications.target(response.notification.request.content.userInfo)
            else { return }
            open(target)
        }

        private func arrived(
            mark: String?, code: String?, target: PushNotifications.Target?
        ) -> UNNotificationPresentationOptions {
            // iOS 18 asks twice about one push and would show it twice.
            if let mark {
                if mark == lastArrived { return [] }
                lastArrived = mark
            }
            if let code {
                phone?.received(code: code)
                return []
            }
            if let target, let model, let shown = model.shownQuestionID,
                target == .init(server: model.servers.activeID ?? target.server, place: .question(shown))
            {
                return .badge
            }
            if case .agent(let id) = target?.place, target?.server == model?.servers.activeID,
                model?.isOnScreen(agent: id) == true
            {
                return .badge
            }
            // Without `badge` iOS ignores the number, also of a push that has nothing else.
            return [.banner, .list, .sound, .badge]
        }
    }
#endif
