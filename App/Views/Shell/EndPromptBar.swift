#if os(macOS)
    import RafikiKit
    import SwiftUI

    /// The question a stop or a close asks on the Mac, the way the cockpit's banner does: each
    /// answer names its key and can be clicked, the question owns the next key, and any other key
    /// cancels. Loud on purpose, so a pending question cannot be mistaken for the status line.
    struct EndPromptBar: View {
        let prompt: EndPrompt
        let onAnswer: (EndPrompt.Option) -> Void
        let onCancel: () -> Void

        var body: some View {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { content }
                VStack(alignment: .leading, spacing: 4) { content }
            }
            .font(.callout.weight(.semibold))
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.yellow)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Question")
        }

        @ViewBuilder private var content: some View {
            Text(prompt.question)
            ForEach(prompt.options, id: \.key) { option in
                answer(option.label) { onAnswer(option) }
            }
            answer("any other key = cancel", action: onCancel)
        }

        private func answer(_ label: String, action: @escaping () -> Void) -> some View {
            Button(action: action) {
                Text(label)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
#endif
