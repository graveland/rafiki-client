import Foundation
import Observation

/// The alerts of this Mac: two for a new question, one for a change that an agent proposes to
/// the standing instructions. All are on by default and kept in UserDefaults.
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

    @ObservationIgnored private let defaults: UserDefaults

    public static let notificationsKey = "alertNotifications"
    public static let popupKey = "alertPopup"
    public static let memoryNotificationsKey = "alertMemoryNotifications"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.notifications = Self.stored(Self.notificationsKey, in: defaults) ?? true
        self.popup = Self.stored(Self.popupKey, in: defaults) ?? true
        self.memoryNotifications = Self.stored(Self.memoryNotificationsKey, in: defaults) ?? true
    }

    private static func stored(_ key: String, in defaults: UserDefaults) -> Bool? {
        guard defaults.object(forKey: key) != nil else { return nil }
        return defaults.bool(forKey: key)
    }
}
