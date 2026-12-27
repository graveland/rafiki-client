import RafikiKit
import SwiftUI

/// What covers the content while the active session cannot be used: sign-in
/// again after expiry, or the version mismatch screen.
struct SessionGateOverlay: View {
    @Bindable var model: AppModel

    var body: some View {
        switch model.gate {
        case .none:
            EmptyView()
        case .signIn:
            SignInView(model: model)
                .id(model.servers.activeID?.uuidString ?? "none")
        case .versionMismatch(let mismatch):
            VersionMismatchView(mismatch: mismatch)
        }
    }
}

/// Which side is older, and the numbers that say so.
struct VersionMismatchView: View {
    let mismatch: VersionMismatch

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(mismatch.summary())
                .font(.headline)
                .multilineTextAlignment(.center)
            VStack(spacing: 4) {
                ForEach(mismatch.details, id: \.self) { Text($0) }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
    }
}
