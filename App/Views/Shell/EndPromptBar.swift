#if os(macOS)
    import SwiftUI

    /// The question a stop or a close asks on the Mac, the way the cockpit's banner does: the
    /// sentence names the key for each answer, the question owns the next key, and any other key
    /// cancels. Loud on purpose, so a pending question cannot be mistaken for the status line.
    struct EndPromptBar: View {
        let text: String

        var body: some View {
            Text(text)
                .font(.callout.weight(.semibold))
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.yellow)
                .accessibilityLabel("Question")
                .accessibilityValue(text)
        }
    }
#endif
