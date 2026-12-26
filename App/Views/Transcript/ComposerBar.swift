import RafikiKit
import RafikiSDK
import SwiftUI

/// The message box and its controls.
struct ComposerBar: View {
    let composer: Composer
    let isOnline: Bool
    let showsStop: Bool
    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var bindable = composer
        VStack(alignment: .leading, spacing: 6) {
            if let error = composer.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message", text: $bindable.text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .lineLimit(1...6)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(bubbleBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .disabled(!isOnline)
                    .focused($isFocused)
                    .onChange(of: composer.focusRequests) { _, _ in isFocused = true }
                    .accessibilityLabel("Message")
                    .onKeyPress(.return, phases: .down) { press in
                        handleReturn(press)
                    }
                if showsStop {
                    Button {
                        Task { await composer.stop() }
                    } label: {
                        Image(systemName: "stop.circle")
                            .font(.title2)
                            .frame(minWidth: 36, minHeight: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop turn")
                    .disabled(!isOnline || composer.isStopping)
                }
                if isOnline {
                    Menu {
                        Button("Queue") {
                            send(.queue)
                        }
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .frame(minWidth: 36, minHeight: 38)
                            .contentShape(Rectangle())
                    } primaryAction: {
                        send(.send)
                    }
                    .accessibilityLabel("Send")
                    .disabled(!composer.canSend)
                } else {
                    Text("Offline")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 8)
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func send(_ action: Composer.Action) {
        guard isOnline, composer.canSend else { return }
        Task { await composer.submit(action) }
    }

    private func handleReturn(_ press: KeyPress) -> KeyPress.Result {
        if press.modifiers == .command {
            send(.queue)
            return .handled
        }
        if press.modifiers.isEmpty {
            send(.send)
            return .handled
        }
        #if os(macOS)
            // A multi-line text field gives Shift-Return no meaning of its own.
            if press.modifiers == .shift {
                let editor = NSApp.currentEvent?.window?.firstResponder as? NSTextView
                editor?.insertNewlineIgnoringFieldEditor(nil)
                return .handled
            }
        #endif
        return .ignored
    }
}

#Preview("Composer") {
    ComposerBar(composer: previewBarComposer(), isOnline: true, showsStop: true)
        .frame(maxWidth: 520)
}

#Preview("Composer: offline") {
    ComposerBar(composer: previewBarComposer(), isOnline: false, showsStop: false)
        .frame(maxWidth: 520)
}

@MainActor
private func previewBarComposer() -> Composer {
    let client = try! RafikiClient(baseURL: URL(string: "https://preview.invalid")!, token: nil)
    return Composer(client: client, childID: "preview")
}
