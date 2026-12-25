#if os(macOS)
    import RafikiKit
    import SwiftUI

    /// The settings window: the quick prompt shortcut and the two question
    /// alerts.
    struct SettingsView: View {
        @Bindable var model: AppModel

        var body: some View {
            @Bindable var alerts = model.alerts
            let hotkey = model.hotkeyCenter
            Form {
                Section("Quick prompt") {
                    LabeledContent("Shortcut") {
                        Text(hotkey.quickPrompt?.displayString ?? "None")
                            .monospaced()
                    }
                    HStack(spacing: 12) {
                        if hotkey.isRecording {
                            Text("Press a key combination. Escape cancels.")
                                .foregroundStyle(.secondary)
                            Button("Cancel") {
                                hotkey.cancelRecording()
                            }
                        } else {
                            Button("Record") {
                                hotkey.startRecording()
                            }
                            Button("Clear") {
                                hotkey.clear()
                            }
                            .disabled(hotkey.quickPrompt == nil)
                        }
                    }
                    if let error = hotkey.registrationError {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
                Section("Questions") {
                    Toggle("Notifications", isOn: $alerts.notifications)
                    Toggle("Popup", isOn: $alerts.popup)
                }
            }
            .formStyle(.grouped)
            .frame(width: 460, height: 320)
            .background(WindowCloseReader { hotkey.cancelRecording() })
            .onDisappear { hotkey.cancelRecording() }
        }
    }
#endif
