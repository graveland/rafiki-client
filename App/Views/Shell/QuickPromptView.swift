#if os(macOS)
    import RafikiKit
    import RafikiSDK
    import SwiftUI

    /// The quick prompt panel: a target agent, one line of text, Return to send
    /// and New agent to open the spawn form with the text as its prompt.
    struct QuickPromptView: View {
        @Bindable var model: AppModel
        @FocusState private var textFocused: Bool

        private var prompt: QuickPrompt {
            model.quickPrompt
        }

        private var candidates: [Agent] {
            guard let session = model.session else { return [] }
            return prompt.candidates(in: session.agents.tree)
        }

        var body: some View {
            @Bindable var prompt = model.quickPrompt
            VStack(alignment: .leading, spacing: 10) {
                Picker("To", selection: targetBinding(prompt)) {
                    Text("Choose an agent").tag("")
                    ForEach(candidates, id: \.id) { agent in
                        Text(agent.title).tag(agent.id)
                    }
                }
                .pickerStyle(.menu)
                .disabled(prompt.isSending)

                TextField("Message", text: $prompt.text)
                    .textFieldStyle(.roundedBorder)
                    .focused($textFocused)
                    .disabled(prompt.isSending)
                    .onSubmit { send() }

                if let error = prompt.error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                HStack(spacing: 12) {
                    Button("New agent") {
                        model.newAgentFromQuickPrompt()
                    }
                    .disabled(!model.canSpawn || prompt.isSending)
                    Spacer(minLength: 0)
                    if prompt.isSending {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Button("Send") {
                        send()
                    }
                    .disabled(!prompt.canSend)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear { textFocused = true }
        }

        private func targetBinding(_ prompt: QuickPrompt) -> Binding<String> {
            Binding(
                get: { prompt.targetID ?? "" },
                set: { prompt.targetID = $0.isEmpty ? nil : $0 }
            )
        }

        private func send() {
            Task { @MainActor in
                await model.sendQuickPrompt()
            }
        }
    }
#endif
