import SwiftUI

/// The moving sign that an agent works.
struct WorkingSymbol: View {
    var body: some View {
        Image(systemName: "progress.indicator")
            .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeat(.continuous))
    }
}

/// Says above the message box what the agent does or waits for right now.
struct ActivityLine: View {
    let text: String
    var isWaiting = false
    /// Whether a click on the line shows more.
    var opens = false

    var body: some View {
        HStack(spacing: 6) {
            if isWaiting {
                Image(systemName: "hourglass").foregroundStyle(.orange)
            } else {
                WorkingSymbol().foregroundStyle(.green)
            }
            Text(text).foregroundStyle(.secondary)
            if opens {
                Image(systemName: "chevron.right")
                    .imageScale(.small)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .font(.footnote)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal)
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    ActivityLine(text: "Running Bash").frame(width: 320)
}
