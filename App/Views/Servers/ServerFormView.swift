import RafikiKit
import SwiftUI

/// The add and edit server form. Both use the same fields and the same check.
struct ServerFormView: View {
    let model: AppModel
    @Bindable var editor: ServerEditor
    let onSave: () async -> Bool
    let onSaveAnyway: () async -> Bool
    let onCancel: (() -> Void)?
    let onDone: (() -> Void)?
    @State private var browserResult: SignInResult?
    @State private var browserToken: String?
    @State private var typedAddress: URL?
    @State private var pendingSaveForce: Bool?

    private var pendingMove: PendingServerMove? {
        guard let pending = model.pendingServerMove, pending.editor === editor else { return nil }
        return pending
    }

    private var isAdding: Bool {
        if case .add = editor.mode { return true }
        return false
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $editor.name)
                    .disabled(editor.isSaving)
                TextField("Address", text: $editor.address)
                    .disabled(editor.isSaving)
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    #endif
                HStack(alignment: .top, spacing: 8) {
                    SecureField("Token", text: $editor.token)
                        .disabled(editor.isSaving)
                    if let address = typedAddress {
                        BrowserSignInButton(address: address) { result in
                            acceptBrowserResult(result, address: address)
                        }
                        .disabled(editor.isSaving)
                    }
                }
                if let expiry = browserResult?.expiresAt {
                    Text(BrowserSignInText.expiresLine(expiry))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if editor.hasStoredToken, editor.token.isEmpty {
                    Text(
                        "Leave the token empty to keep the saved one. A new scheme, host or port discards it."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            } header: {
                Text("Server")
            }

            if let problem = editor.problem {
                Section {
                    Text(problem)
                        .foregroundStyle(.red)
                }
            }

            if editor.canSaveAnyway {
                Section {
                    Button {
                        requestSave(force: true)
                    } label: {
                        if editor.isSaving {
                            ProgressView()
                        } else {
                            Text("Save anyway")
                        }
                    }
                    .disabled(editor.isSaving)
                } footer: {
                    Text("The server could not be reached to check the address and token.")
                }
            }
        }
        .navigationTitle(editor.title)
        .toolbar {
            if let onCancel {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                        .disabled(editor.isSaving)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    requestSave(force: false)
                } label: {
                    if editor.isSaving {
                        ProgressView()
                    } else {
                        Text("Save")
                    }
                }
                .disabled(editor.isSaving)
            }
        }
        .onChange(of: editor.name) { _, _ in editor.clearCheck() }
        .onChange(of: editor.address, initial: true) { _, newValue in
            editor.clearCheck()
            let next = try? ServerAddress.parse(
                newValue, allowsLoopbackHTTP: AppModel.allowsLoopbackHTTP)
            if ServerBrowserSignIn.clearsToken(
                previous: typedAddress, next: next, token: editor.token,
                browserToken: browserToken)
            {
                editor.token = ""
                browserToken = nil
            }
            browserResult = nil
            typedAddress = next
        }
        .onChange(of: editor.token) { _, _ in
            editor.clearCheck()
            if editor.token != browserToken {
                browserToken = nil
                browserResult = nil
            } else if editor.token != browserResult?.token {
                browserResult = nil
            }
        }
        .alert(
            QuestionTypedText.discardTitle,
            isPresented: Binding(
                get: { pendingSaveForce != nil },
                set: { presented in
                    if !presented { pendingSaveForce = nil }
                }
            ),
            presenting: pendingSaveForce
        ) { force in
            Button("Discard", role: .destructive) {
                pendingSaveForce = nil
                performSave(force: force)
            }
            Button("Cancel", role: .cancel) {
                pendingSaveForce = nil
            }
        } message: { _ in
            Text(QuestionTypedText.discardMessage)
        }
        .alert(
            pendingMove.map { ServerActionText.moveTitle($0.server) } ?? "",
            isPresented: Binding(
                get: { pendingMove != nil },
                set: { presented in
                    if !presented { model.cancelServerMove() }
                }
            ),
            presenting: pendingMove
        ) { move in
            Button("Move", role: .destructive) {
                Task {
                    if await model.confirmServerMove(move) {
                        onDone?()
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                model.cancelServerMove()
            }
        } message: { move in
            Text(ServerActionText.moveMessage(move.server))
        }
        .onDisappear {
            if pendingMove != nil {
                model.cancelServerMove()
            }
        }
    }

    private func acceptBrowserResult(_ result: SignInResult, address: URL) {
        guard ServerBrowserSignIn.applies(resultAddress: address, currentAddress: typedAddress) else {
            return
        }
        browserResult = result
        browserToken = result.token
        editor.token = result.token
    }

    private func requestSave(force: Bool) {
        #if os(macOS)
            if isAdding, model.mac.popupHasTypedText {
                pendingSaveForce = force
                return
            }
        #endif
        performSave(force: force)
    }

    private func performSave(force: Bool) {
        Task {
            let saved = force ? await onSaveAnyway() : await onSave()
            if saved {
                onDone?()
            }
        }
    }
}
