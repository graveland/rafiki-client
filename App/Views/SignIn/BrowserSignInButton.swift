import Foundation
import RafikiKit
import RafikiSDK
import SwiftUI

struct BrowserSignInButton: View {
    private let address: URL
    private let onSignedIn: (SignInResult) -> Void

    @State private var task: Task<Void, Never>?
    @State private var isSigningIn = false
    @State private var errorMessage: String?

    init(address: URL, onSignedIn: @escaping (SignInResult) -> Void) {
        self.address = address
        self.onSignedIn = onSignedIn
    }

    private static var isAvailable: Bool {
        #if os(iOS)
            OIDCSignIn.isAvailableOnIOS
        #else
            true
        #endif
    }

    var body: some View {
        if Self.isAvailable {
            VStack(alignment: .leading, spacing: 6) {
                if isSigningIn {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Waiting for the browser")
                        Button("Cancel") { task?.cancel() }
                    }
                } else {
                    Button("Sign in with browser") { signIn() }
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            .onDisappear { task?.cancel() }
        }
    }

    private func signIn() {
        errorMessage = nil
        isSigningIn = true
        let address = self.address
        let onSignedIn = self.onSignedIn
        task = Task { @MainActor in
            defer {
                isSigningIn = false
                task = nil
            }
            let client: RafikiClient
            do {
                client = try RafikiClient(baseURL: address, token: nil)
            } catch {
                errorMessage = error.localizedDescription
                return
            }
            defer { client.shutdown() }
            do {
                let result = try await OIDCSignIn.run(
                    client: client,
                    clientHost: ProcessInfo.processInfo.hostName,
                    present: presentBrowser)
                onSignedIn(result)
            } catch is CancellationError {
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
