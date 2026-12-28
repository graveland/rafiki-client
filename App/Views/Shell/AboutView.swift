import RafikiKit
import SwiftUI

/// What this app was built from.
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    private let stamp = BuildStamp(info: Bundle.main.infoDictionary ?? [:])
    private let sourceCode = URL(string: "https://github.com/graveland/rafiki-client")!
    /// App Store Connect has this address too, so the file keeps its name.
    private let privacyPolicy = URL(
        string: "https://github.com/graveland/rafiki-client/blob/main/PRIVACY.md")!

    var body: some View {
        NavigationStack {
            Form {
                Section("Rafiki") {
                    LabeledContent("App version", value: stamp.release)
                    LabeledContent("Built for rafiki", value: stamp.version)
                    LabeledContent("App build", value: stamp.build)
                    LabeledContent("App commit", value: stamp.appCommit)
                    LabeledContent("Rafiki commit", value: stamp.rafikiCommit)
                    LabeledContent("Protocol epoch", value: "\(stamp.epoch)")
                }
                Section {
                    Link("Source code", destination: sourceCode)
                    Link("Privacy policy", destination: privacyPolicy)
                    NavigationLink("Licenses") { LicensesView() }
                } footer: {
                    Text("Copyright 2026 Brent Graveland. Apache License 2.0.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("About Rafiki")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
            .frame(minWidth: 440, minHeight: 460)
        #endif
    }
}
