import RafikiKit
import SwiftUI

/// One server in a list: its name, address and whether it is the active one.
struct ServerRowView: View {
    let server: ServerProfile
    let isActive: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(server.displayName)
                    .lineLimit(1)
                Text(server.url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if isActive {
                Image(systemName: "checkmark")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Active server")
            }
        }
        .contentShape(Rectangle())
    }
}

/// The context menu for one saved server.
struct ServerActionsMenuContent: View {
    let server: ServerProfile
    let onEdit: () -> Void
    let onSignOut: () -> Void
    let onRemove: () -> Void

    var body: some View {
        Button("Edit", action: onEdit)
        Button("Sign out", action: onSignOut)
        Button("Remove", role: .destructive, action: onRemove)
    }
}
