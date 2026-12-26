import RafikiKit
import SwiftUI

/// The sign-in form shown over the content when the token has expired or is
/// missing. It keeps the cache, the composers and any open form.
struct SignInView: View {
    @Bindable var model: AppModel
    @State private var token = ""
    @State private var isChecking = false
    @State private var problem: String?
    @State private var browserToken: String?
    @State private var expiryLine: String?
    @FocusState private var tokenFocused: Bool

    private var server: ServerProfile? {
        model.servers.active
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Sign in again", systemImage: "person.badge.key")
                .font(.title3)
            if let server {
                Text(server.displayName)
                    .font(.headline)
                Text(server.url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("Anything you have typed stays while you sign in again.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                SecureField("Token", text: $token)
                    .textFieldStyle(.roundedBorder)
                    .focused($tokenFocused)
                    .disabled(isChecking)
                    .onSubmit { submit() }
                if let server {
                    BrowserSignInButton(address: server.url) { result in
                        browserSignedIn(result)
                    }
                    .disabled(isChecking)
                }
            }
            if let expiryLine {
                Text(expiryLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack {
                Button {
                    submit()
                } label: {
                    if isChecking {
                        ProgressView()
                    } else {
                        Text("Sign in")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isChecking || trimmedToken.isEmpty)
                Spacer()
            }
        }
        .padding(24)
        .frame(maxWidth: 420, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .onAppear { tokenFocused = true }
        .onChange(of: token) { _, newValue in
            if newValue != browserToken {
                browserToken = nil
                expiryLine = nil
            }
        }
    }

    private var trimmedToken: String {
        token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func submit() {
        submit(entered: token)
    }

    private func browserSignedIn(_ result: SignInResult) {
        browserToken = result.token
        token = result.token
        expiryLine = result.expiresAt.map { BrowserSignInText.expiresLine($0) }
        submit(entered: result.token)
    }

    private func submit(entered: String) {
        guard !isChecking, let server,
            !entered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        let serverID = server.id
        isChecking = true
        problem = nil
        Task { @MainActor in
            let failure = await model.signIn(serverID: serverID, token: entered)
            isChecking = false
            if let failure {
                problem = failure
            }
        }
    }
}
