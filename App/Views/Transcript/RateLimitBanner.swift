import RafikiKit
import SwiftUI

/// Says that a rate limit stopped the agent and when the daemon resumes it.
struct RateLimitBanner: View {
    let resumeAt: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            Label(
                RateLimitPause.countdown(resumeAt: resumeAt, now: context.date),
                systemImage: "hourglass"
            )
            .font(.footnote)
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal)
        .padding(.top, 6)
    }
}

#Preview {
    RateLimitBanner(resumeAt: .now.addingTimeInterval(5400)).frame(width: 420)
}
