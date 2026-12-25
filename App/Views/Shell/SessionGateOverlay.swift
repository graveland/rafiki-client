import RafikiKit
import SwiftUI

/// What covers the content while the active session cannot be used: sign-in
/// again after expiry, or the epoch mismatch screen.
struct SessionGateOverlay: View {
    @Bindable var model: AppModel

    var body: some View {
        switch model.gate {
        case .none:
            EmptyView()
        case .signIn:
            SignInView(model: model)
                .id(model.servers.activeID?.uuidString ?? "none")
        case .epochMismatch(let app, let daemon):
            EpochMismatchView(app: app, daemon: daemon)
        }
    }
}

/// Both epochs and which side is older.
struct EpochMismatchView: View {
    let app: Int
    let daemon: Int?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(EpochMismatchText.summary(app: app, daemon: daemon))
                .font(.headline)
                .multilineTextAlignment(.center)
            VStack(spacing: 4) {
                Text(EpochMismatchText.appLine(app))
                Text(EpochMismatchText.serverLine(daemon))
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
