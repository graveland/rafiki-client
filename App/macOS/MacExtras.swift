#if os(macOS)
    import AppKit
    import Foundation
    import Observation
    import RafikiKit
    import RafikiPush
    import RafikiSDK
    import SwiftUI

    /// The macOS extras: the question alerts and popup, the quick prompt panel
    /// and hotkey, the notification wiring and the main window control.
    @MainActor @Observable
    final class MacExtras {
        let alerts: AlertSettings
        let quickPrompt: QuickPrompt
        let hotkeyCenter: HotkeyCenter

        /// The question the popup panel shows while it is visible.
        private(set) var popupQuestionID: String?
        /// Whether the popup's question sheet holds unsent typed text.
        private(set) var popupHasTypedText = false
        /// The popup action waiting for the operator to discard typed text.
        private(set) var pendingPopupDiscard: PopupDiscardAction?

        /// A popup action that discards the question sheet's typed text when confirmed.
        enum PopupDiscardAction: Equatable {
            case close
            case openAgent(String)
        }

        @ObservationIgnored private weak var owner: AppModel?
        @ObservationIgnored private weak var session: ServerSession?
        @ObservationIgnored private let notifier = QuestionNotifier.shared
        @ObservationIgnored private var planner = QuestionAlertPlanner()
        @ObservationIgnored private let defaults: UserDefaults
        @ObservationIgnored private let questionPopupPanel: FloatingPanel
        @ObservationIgnored private let quickPromptPanel: FloatingPanel
        @ObservationIgnored private weak var mainWindow: NSWindow?
        @ObservationIgnored private var windowOpener: (@MainActor () -> Void)?
        @ObservationIgnored private var libraryOpener: (@MainActor () -> Void)?
        /// The notifications of proposals that may still be shown.
        @ObservationIgnored private var postedProposals: Set<String> = []
        @ObservationIgnored private var wakeObserver: NSObjectProtocol?
        @ObservationIgnored private var activation: Task<Void, Never>?
        @ObservationIgnored private var presence: PresenceReport?
        /// The notifications of notices that may still be shown.
        @ObservationIgnored private var postedNotices: Set<String> = []
        /// Messages that are seen because their notification was shown, which has to stay.
        @ObservationIgnored private var shownNotices: Set<String> = []

        init(defaults: UserDefaults) {
            self.defaults = defaults
            self.alerts = AlertSettings(defaults: defaults)
            self.quickPrompt = QuickPrompt(defaults: defaults)
            self.hotkeyCenter = .shared
            self.questionPopupPanel = FloatingPanel(
                title: "Question",
                frameAutosaveName: "rafiki.questionWindow",
                defaultContentSize: NSSize(width: 1100, height: 750),
                minContentSize: NSSize(width: 860, height: 400),
                isInWindowCycle: true)
            self.quickPromptPanel = FloatingPanel(
                title: "Quick prompt",
                frameAutosaveName: "rafiki.quickPrompt",
                defaultContentSize: NSSize(width: 460, height: 200),
                minContentSize: NSSize(width: 360, height: 150))
        }

        /// Points the shared hotkey and notification callbacks at the app.
        func connect(_ owner: AppModel) {
            self.owner = owner
            hotkeyCenter.onPress = { [weak self] action in
                switch action {
                case .quickPrompt: self?.toggleQuickPrompt()
                case .toggleApp: self?.toggleApp()
                }
            }
            notifier.onScreenQuestion = { [weak self] in self?.onScreenQuestionID }
            notifier.onOpen = { [weak self] id in self?.openNotification(id) }
            questionPopupPanel.onClose = { [weak self] in
                self?.popupQuestionID = nil
                self?.popupHasTypedText = false
                self?.pendingPopupDiscard = nil
            }
            questionPopupPanel.onRequestClose = { [weak self] in
                self?.requestCloseQuestionPopup()
            }
            if wakeObserver == nil {
                wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didWakeNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.owner?.resumeActive()
                    }
                }
            }
        }

        isolated deinit {
            if let wakeObserver {
                NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            }
        }

        func installWindowOpeners(
            main: @escaping @MainActor () -> Void, library: @escaping @MainActor () -> Void
        ) {
            windowOpener = main
            libraryOpener = library
        }

        func setMainWindow(_ window: NSWindow?) {
            mainWindow = window
        }

        func isMainWindow(_ window: NSWindow?) -> Bool {
            window != nil && window === mainWindow
        }

        /// Whether nothing in the main window holds its keyboard.
        var mainWindowIsBare: Bool {
            guard let mainWindow else { return false }
            return mainWindow.firstResponder === mainWindow
        }

        /// Whether a sheet or an alert is in front of the main window.
        var mainWindowHasSheet: Bool { mainWindow?.attachedSheet != nil }

        func revealMainWindow() {
            NSApp.activate(ignoringOtherApps: true)
            windowOpener?()
            guard let window = mainWindow else { return }
            if window.isMiniaturized {
                window.deminiaturize(nil)
                window.makeKeyAndOrderFront(nil)
            } else if window.isVisible {
                window.makeKeyAndOrderFront(nil)
            }
        }

        /// Brings the main window forward with the keyboard in the current agent's message
        /// box. When the window already has the keyboard, hides Rafiki instead, which gives the
        /// keyboard back to the app before it.
        func toggleApp() {
            activation?.cancel()
            if mainWindowHasKeyboard {
                NSApp.hide(nil)
                return
            }
            NSApp.unhide(nil)
            revealMainWindow()
            owner?.focusMessageBox()
            // The system can refuse an app that asks for itself. Opening its bundle is not refused.
            activation = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, !NSApp.isActive else { return }
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                _ = try? await NSWorkspace.shared.openApplication(
                    at: Bundle.main.bundleURL, configuration: configuration)
            }
        }

        /// Whether the key window is the main one or a sheet on it.
        var mainWindowHasKeyboard: Bool {
            guard NSApp.isActive, let mainWindow, mainWindow.isVisible else { return false }
            var window = NSApp.keyWindow
            while let current = window {
                if current === mainWindow { return true }
                window = current.sheetParent
            }
            return false
        }

        // MARK: - Session

        func sessionOpened(_ opened: ServerSession) {
            session = opened
            quickPrompt.client = opened.client
            presence = PresenceReport(client: opened.client) { [weak self] in
                // Also the moment to find that the person came back to an open conversation.
                self?.owner?.seeOpenAgent()
                return self?.isPersonHere ?? false
            }
            presence?.start()
            opened.notices.onNew = { [weak self] in self?.noticeArrived($0) }
            opened.notices.onClosed = { [weak self] in self?.noticeClosed($0) }
            opened.notices.onChange = { [weak self] in self?.owner?.seeOpenAgent() }
            opened.questions.onNewlyActionable = { [weak self] questions in
                self?.newlyActionable(questions)
            }
            opened.memory.onChange = { [weak self, weak opened] proposed in
                guard let self, let opened, session === opened else { return }
                proposalsChanged(opened, proposed)
            }
            watchQuestions(opened.questions)
            watchTree(opened.agents)
            reconcileNotifications()
        }

        /// Forgets the session. When `replacing` is true a new session for the
        /// same server is opening, so the panels and the posted notifications
        /// stay; otherwise the notifications are withdrawn and the panels hide.
        func sessionClosed(replacing: Bool) {
            session = nil
            presence = nil
            quickPrompt.client = nil
            guard !replacing else { return }
            quickPrompt.clear()
            let ids = planner.forgetAll()
            if !ids.isEmpty {
                notifier.withdraw(ids: ids)
            }
            notifier.withdraw(ids: Array(postedProposals))
            postedProposals = []
            notifier.withdraw(ids: Array(postedNotices))
            postedNotices = []
            hideQuestionPopup()
            hideQuickPrompt()
        }

        /// Whether a question of the open server would be seen on this Mac now.
        private var isPersonHere: Bool {
            (alerts.notifications || alerts.popup || NSApp.isActive) && isPersonAtMac
        }

        private var isPersonAtMac: Bool {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            if session?["CGSSessionScreenIsLocked"] as? Bool == true { return false }
            // Any kind of input, which has no name in Swift.
            guard let anyInput = CGEventType(rawValue: ~0) else { return false }
            return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) < 60
        }

        func agentSelected(_ id: String?) {
            QuickPrompt.rememberViewed(id, defaults: defaults)
        }

        // MARK: - Memory proposals

        private static let proposalPrefix = "memory:"

        private func proposalsChanged(
            _ session: ServerSession, _ proposed: [Rafiki_V1_PendingMemory]
        ) {
            let waiting = Set(session.memory.items.map { Self.proposalPrefix + $0.id })
            let decided = postedProposals.subtracting(waiting)
            if !decided.isEmpty {
                notifier.withdraw(ids: Array(decided))
                postedProposals.subtract(decided)
            }
            guard alerts.memoryNotifications else { return }
            for item in proposed {
                let agent = session.agents.tree.agent(item.pendingByChild)?.title ?? "An agent"
                let id = Self.proposalPrefix + item.id
                postedProposals.insert(id)
                notifier.post(
                    id: id, title: "\(agent) wants to change its instructions",
                    body: "\(MemoryDiff.Change(item).title): \(VisibleText(item.path).plain)")
            }
        }

        // MARK: - Notices

        private static let noticePrefix = "notice:"

        private func noticeArrived(_ notice: Rafiki_V1_Notice) {
            let kind = PushMessage.Kind(rawValue: notice.kind) ?? .notice
            let wanted =
                switch kind {
                case .result: alerts.resultNotifications
                case .trouble: alerts.troubleNotifications
                default: alerts.noticeNotifications
                }
            guard wanted, owner?.isOnScreen(agent: notice.agentID) != true else { return }
            // The name of the agent as it is now, and in the ID what a click opens.
            let agent = session?.agents.tree.agent(notice.agentID)?.title ?? notice.agentName
            let id = "\(Self.noticePrefix)\(notice.id):\(notice.agentID)"
            postedNotices.insert(id)
            let body = [notice.title, PushText.plain(notice.body)].filter { !$0.isEmpty }
            notifier.post(
                id: id, title: agent.isEmpty ? "Rafiki" : agent, body: body.joined(separator: "\n")
            ) { [weak self] in
                // A message is said once it was shown. A result stays in the list, and trouble lasts.
                guard let self, kind == .notice, isPersonAtMac else { return }
                shownNotices.insert(notice.id)
                session?.notices.see([notice])
            }
        }

        private func noticeClosed(_ id: String) {
            // Its notification has just appeared.
            if shownNotices.remove(id) != nil { return }
            let gone = postedNotices.filter { $0.hasPrefix("\(Self.noticePrefix)\(id):") }
            notifier.withdraw(ids: Array(gone))
            postedNotices.subtract(gone)
        }

        /// Whether the conversation in the main window is before the person.
        var showsMainWindow: Bool {
            NSApp.isActive && mainWindow?.isVisible == true && isPersonAtMac
        }

        func openApprovals() { openLibrary(.approvals) }

        func openLibrary(_ section: LibrarySection) {
            NSApp.activate(ignoringOtherApps: true)
            owner?.librarySection = section
            libraryOpener?()
        }

        // MARK: - Questions

        private var onScreenQuestionID: String? {
            if let popupQuestionID { return popupQuestionID }
            return owner?.shownQuestionID
        }

        private func newlyActionable(_ fresh: [Rafiki_V1_Question]) {
            guard let session else { return }
            let plan = planner.plan(
                fresh: fresh,
                current: session.questions.questions,
                onScreenID: onScreenQuestionID,
                notifications: alerts.notifications,
                popup: alerts.popup)
            if let popupID = plan.popupID {
                showQuestionPopup(popupID)
            }
            for question in plan.post {
                notifier.post(question)
            }
            if !plan.withdraw.isEmpty {
                notifier.withdraw(ids: plan.withdraw)
            }
        }

        private func questionsChanged(_ store: QuestionStore) {
            guard let session, session.questions === store else { return }
            let plan = planner.plan(
                fresh: [],
                current: store.questions,
                onScreenID: onScreenQuestionID,
                notifications: alerts.notifications,
                popup: alerts.popup)
            if !plan.withdraw.isEmpty {
                notifier.withdraw(ids: plan.withdraw)
            }
        }

        private func reconcileNotifications() {
            guard let session else { return }
            questionsChanged(session.questions)
        }

        private func openNotification(_ id: String) {
            guard let owner else { return }
            if id.hasPrefix(Self.proposalPrefix) {
                openApprovals()
                return
            }
            if id.hasPrefix(Self.noticePrefix), let agent = id.split(separator: ":").last {
                postedNotices.remove(id)
                owner.selectAgent(String(agent))
                revealMainWindow()
                return
            }
            if !owner.openQuestionFromAlert(id) {
                discardQuestionAlert(id)
            }
        }

        /// Forgets a clicked alert and withdraws its delivered notification.
        func discardQuestionAlert(_ id: String) {
            planner.forget(id)
            if let clean = QuestionAlerts.normalizedID(id) {
                notifier.withdraw(ids: [clean])
            }
        }

        /// The popup takes the keyboard, so Escape closes it, only from Rafiki itself and
        /// never from a text field.
        private var canTakeKeyboard: Bool {
            NSApp.isActive && !(NSApp.keyWindow?.firstResponder is NSText)
        }

        private func showQuestionPopup(_ id: String) {
            guard let owner else { return }
            popupQuestionID = id
            questionPopupPanel.show(
                QuestionPopupView(model: owner, questionID: id), makeKey: canTakeKeyboard)
        }

        func hideQuestionPopup() {
            pendingPopupDiscard = nil
            questionPopupPanel.hide()
            popupQuestionID = nil
            popupHasTypedText = false
        }

        func setPopupHasTypedText(_ hasTypedText: Bool) {
            popupHasTypedText = hasTypedText
        }

        func requestCloseQuestionPopup() {
            if popupHasTypedText {
                pendingPopupDiscard = .close
            } else {
                hideQuestionPopup()
            }
        }

        func requestOpenAgentFromQuestionPopup(_ agentID: String) {
            if popupHasTypedText {
                pendingPopupDiscard = .openAgent(agentID)
            } else {
                performPopupDiscardAction(.openAgent(agentID))
            }
        }

        func confirmPopupDiscard(_ action: PopupDiscardAction) {
            pendingPopupDiscard = nil
            performPopupDiscardAction(action)
        }

        func cancelPopupDiscard() {
            pendingPopupDiscard = nil
        }

        private func performPopupDiscardAction(_ action: PopupDiscardAction) {
            switch action {
            case .close:
                hideQuestionPopup()
            case .openAgent(let id):
                hideQuestionPopup()
                owner?.selectAgent(id)
                revealMainWindow()
            }
        }

        // MARK: - Quick prompt

        func showQuickPrompt() {
            guard let owner else { return }
            quickPrompt.useLastViewedTargetIfBlank()
            if let session {
                quickPrompt.dropUnavailableTarget(in: session.agents.tree)
            }
            quickPromptPanel.show(QuickPromptView(model: owner), makeKey: true)
        }

        /// Typed text stays for the next time the panel opens.
        func toggleQuickPrompt() {
            if quickPromptPanel.isVisible {
                hideQuickPrompt()
            } else {
                showQuickPrompt()
            }
        }

        func hideQuickPrompt() {
            quickPromptPanel.hide()
        }

        // MARK: - Observation

        private func watchQuestions(_ store: QuestionStore) {
            withObservationTracking {
                _ = store.questions
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, let session = self.session,
                        session.questions === store
                    else { return }
                    self.questionsChanged(store)
                    self.watchQuestions(store)
                }
            }
        }

        private func watchTree(_ store: AgentStore) {
            withObservationTracking {
                _ = store.tree
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, let session = self.session, session.agents === store
                    else { return }
                    self.quickPrompt.dropUnavailableTarget(in: store.tree)
                    self.watchTree(store)
                }
            }
        }
    }
#endif
