#if os(macOS)
    import RafikiKit
    import SwiftUI

    struct SettingsView: View {
        let model: AppModel
        let updater: AppUpdater

        var body: some View {
            TabView {
                GeneralSettingsView(model: model, updater: updater)
                    .tabItem { Label("General", systemImage: "gearshape") }
                PresetsView(model: model)
                    .frame(width: 600, height: 560)
                    .tabItem { Label("Presets", systemImage: "square.stack.3d.up") }
            }
        }
    }

    /// The global shortcuts, the two question alerts and the update check.
    private struct GeneralSettingsView: View {
        @Bindable var model: AppModel
        let updater: AppUpdater

        var body: some View {
            @Bindable var alerts = model.alerts
            let hotkey = model.hotkeyCenter
            Form {
                Section {
                    ShortcutRow(
                        hotkey: hotkey, action: .toggleApp, title: "Show or hide Rafiki",
                        detail: "Opens on the current agent, ready to type.")
                    ShortcutRow(
                        hotkey: hotkey, action: .quickPrompt, title: "Quick prompt",
                        detail: "A small panel that sends one message to an agent.")
                } header: {
                    Text("Shortcuts")
                } footer: {
                    Text("They work from any app. Press one again to hide what it opened.")
                        .foregroundStyle(.secondary)
                }
                Section("Questions") {
                    Toggle("Notifications", isOn: $alerts.notifications)
                    Toggle("Popup", isOn: $alerts.popup)
                }
                Section("Updates") {
                    Toggle(
                        "Check for updates automatically",
                        isOn: Binding(
                            get: { updater.checksAutomatically },
                            set: { updater.setChecksAutomatically($0) }))
                }
            }
            .formStyle(.grouped)
            .frame(width: 480, height: 460)
            .background(WindowCloseReader { hotkey.cancelRecording() })
            .onDisappear { hotkey.cancelRecording() }
        }
    }

    private struct ShortcutRow: View {
        let hotkey: HotkeyCenter
        let action: HotkeyCenter.Action
        let title: String
        let detail: String

        var body: some View {
            LabeledContent {
                HStack(spacing: 8) {
                    if hotkey.recording == action {
                        Text("Press keys").foregroundStyle(.secondary)
                        Button("Cancel") { hotkey.cancelRecording() }
                    } else {
                        Text(hotkey.combos[action]?.displayString ?? "None").monospaced()
                        Button("Record") { hotkey.startRecording(action) }
                            .accessibilityLabel("Record \(title)")
                        Button("Clear") { hotkey.clear(action) }
                            .disabled(hotkey.combos[action] == nil)
                            .accessibilityLabel("Clear \(title)")
                    }
                }
            } label: {
                Text(title)
                if let error = hotkey.registrationErrors[action] {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text(detail)
                }
            }
        }
    }
#endif
