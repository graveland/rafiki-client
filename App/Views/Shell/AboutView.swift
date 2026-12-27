import RafikiKit
import SwiftUI

/// What this app was built from.
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    private let stamp = BuildStamp(info: Bundle.main.infoDictionary ?? [:])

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
            }
            .navigationTitle("About Rafiki")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .frame(minWidth: 360, minHeight: 260)
    }
}
