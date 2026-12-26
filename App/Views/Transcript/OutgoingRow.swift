import RafikiKit
import SwiftUI

/// A message the transcript does not show yet: grey until the agent has it, red with a
/// way to try again when the send failed.
struct OutgoingRow: View {
    let message: OutgoingMessage
    let isOnline: Bool
    let retry: () -> Void
    let edit: () -> Void
    let discard: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            ChatBubbleChrome(side: .trailing, background: Color.secondary.opacity(0.35)) {
                VStack(alignment: .trailing, spacing: 6) {
                    ContentImages(images: message.images.map(\.data))
                    if !message.text.isEmpty {
                        Text(message.text)
                            .textSelection(.enabled)
                    }
                }
            }
            status
                .font(.caption)
        }
        .padding(.horizontal)
    }

    @ViewBuilder private var status: some View {
        switch message.state {
        case .sending:
            Text(isOnline ? "Sending" : "Waiting for the server")
                .foregroundStyle(.secondary)
        case .sent:
            Label("Sent, not read yet", systemImage: "checkmark")
                .foregroundStyle(.secondary)
        case .failed(let reason):
            VStack(alignment: .trailing, spacing: 6) {
                Label(reason, systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.trailing)
                HStack(spacing: 8) {
                    Button("Delete", role: .destructive, action: discard)
                    Button("Edit", action: edit)
                    Button("Retry", action: retry)
                        .disabled(!isOnline)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}
