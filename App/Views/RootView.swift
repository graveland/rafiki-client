import MarkdownUI
import RafikiKit
import SwiftUI

struct RootView: View {
    private let stamp = BuildStamp(info: Bundle.main.infoDictionary ?? [:])

    var body: some View {
        Markdown("**rafiki** \(stamp.rafikiCommit), epoch \(stamp.epoch)")
            .padding()
    }
}
