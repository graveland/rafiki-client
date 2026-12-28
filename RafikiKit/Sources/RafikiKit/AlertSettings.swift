import Foundation
import Observation

/// The alerts of this Mac: two for a new question, and one each for a change that an agent proposes
/// to the standing instructions, for what an agent tells without a question, for its results and for
/// its trouble. All are on by default and kept in UserDefaults.
@MainActor @Observable
public final class AlertSettings {
    public var notifications: Bool {
        didSet {
            guard notifications != oldValue else { return }
            defaults.set(notifications, forKey: Self.notificationsKey)
        }
    }
    public var popup: Bool {
        didSet {
            guard popup != oldValue else { return }
            defaults.set(popup, forKey: Self.popupKey)
        }
    }

    public var memoryNotifications: Bool {
        didSet {
            guard memoryNotifications != oldValue else { return }
            defaults.set(memoryNotifications, forKey: Self.memoryNotificationsKey)
        }
    }

    public var noticeNotifications: Bool {
        didSet {
            guard noticeNotifications != oldValue else { return }
            defaults.set(noticeNotifications, forKey: Self.noticeNotificationsKey)
        }
    }

    public var resultNotifications: Bool {
        didSet {
            guard resultNotifications != oldValue else { return }
            defaults.set(resultNotifications, forKey: Self.resultNotificationsKey)
        }
    }

    public var troubleNotifications: Bool {
        didSet {
            guard troubleNotifications != oldValue else { return }
            defaults.set(troubleNotifications, forKey: Self.troubleNotificationsKey)
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    public static let notificationsKey = "alertNotifications"
    public static let popupKey = "alertPopup"
    public static let memoryNotificationsKey = "alertMemoryNotifications"
    public static let noticeNotificationsKey = "alertNoticeNotifications"
    public static let resultNotificationsKey = "alertResultNotifications"
    public static let troubleNotificationsKey = "alertTroubleNotifications"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.notifications = Self.stored(Self.notificationsKey, in: defaults) ?? true
        self.popup = Self.stored(Self.popupKey, in: defaults) ?? true
        self.memoryNotifications = Self.stored(Self.memoryNotificationsKey, in: defaults) ?? true
        self.noticeNotifications = Self.stored(Self.noticeNotificationsKey, in: defaults) ?? true
        self.resultNotifications = Self.stored(Self.resultNotificationsKey, in: defaults) ?? true
        self.troubleNotifications = Self.stored(Self.troubleNotificationsKey, in: defaults) ?? true
    }

    private static func stored(_ key: String, in defaults: UserDefaults) -> Bool? {
        guard defaults.object(forKey: key) != nil else { return nil }
        return defaults.bool(forKey: key)
    }
}
