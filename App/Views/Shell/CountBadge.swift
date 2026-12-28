import SwiftUI

/// A count of questions that wait for an answer.
struct CountBadge: View {
    let count: Int

    var body: some View {
        Text(count, format: .number)
            .font(.subheadline.bold())
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(minWidth: 26, minHeight: 26)
            .background(Color.red, in: Capsule())
            .fixedSize()
            .accessibilityLabel(count == 1 ? "1 thing waits for you" : "\(count) things wait for you")
    }
}
