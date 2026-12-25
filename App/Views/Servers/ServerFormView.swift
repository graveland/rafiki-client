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
    @State private var typedAddress: URL?

    private var pendingMove: PendingServerMove? {
        guard let pending = model.pendingServerMove, pending.editor === editor else { return nil }
        return pending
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
                            browserResult = result
                            editor.token = result.token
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
                        Task {
                            if await onSaveAnyway() {
                                onDone?()
                            }
                        }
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
                    Task {
                        if await onSave() {
                            onDone?()
                        }
                    }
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
            browserResult = nil
            typedAddress = try? ServerAddress.parse(
                newValue, allowsLoopbackHTTP: AppModel.allowsLoopbackHTTP)
        }
        .onChange(of: editor.token) { _, _ in
            editor.clearCheck()
            if editor.token != browserResult?.token {
                browserResult = nil
            }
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
}
