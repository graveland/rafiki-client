import RafikiKit
import SwiftUI

/// The line above cached content: how old what is drawn is.
struct OfflineBanner: View {
    let cachedAt: Date?

    var body: some View {
        if let cachedAt {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(CachedAge.line(cachedAt: cachedAt, now: context.date))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                    .background(Color.secondary.opacity(0.08))
            }
        }
    }
}
