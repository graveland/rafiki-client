import Foundation
import Testing

@testable import RafikiKit

private struct TestDefaults {
    let suite: String
    let defaults: UserDefaults

    init() {
        suite = "AlertSettingsTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            fatalError("cannot open a defaults suite")
        }
        self.defaults = defaults
    }

    func remove() {
        defaults.removePersistentDomain(forName: suite)
    }
}

@MainActor
@Suite struct AlertSettingsTests {
    @Test func bothSettingsDefaultToTrue() {
        let defaults = TestDefaults()
        defer { defaults.remove() }

        let settings = AlertSettings(defaults: defaults.defaults)
        #expect(settings.notifications)
        #expect(settings.popup)
    }

    @Test func bothSettingsPersist() {
        let defaults = TestDefaults()
        defer { defaults.remove() }

        let settings = AlertSettings(defaults: defaults.defaults)
        settings.notifications = false
        settings.popup = false

        let reloaded = AlertSettings(defaults: defaults.defaults)
        #expect(!reloaded.notifications)
        #expect(!reloaded.popup)

        reloaded.notifications = true
        #expect(AlertSettings(defaults: defaults.defaults).notifications)
        #expect(!AlertSettings(defaults: defaults.defaults).popup)
    }
}
