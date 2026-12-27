import PhotosUI
import RafikiKit
import RafikiSDK
import SwiftUI

/// The message box and its controls.
struct ComposerBar: View {
    let composer: Composer
    let isOnline: Bool
    let showsStop: Bool
    /// The last row of the transcript, which a sent message follows.
    var lastRow: String?
    var context: ContextInfo?
    @FocusState private var isFocused: Bool
    @State private var isPickingPhotos = false
    @State private var isPickingFiles = false
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
        @Bindable var bindable = composer
        VStack(alignment: .leading, spacing: 6) {
            if let error = composer.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            if !composer.attachments.isEmpty || composer.isPreparing {
                attachmentStrip
            }
            HStack(alignment: .bottom, spacing: 8) {
                attachMenu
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
                    .onChange(of: composer.focusRequests, initial: true) { _, _ in
                        if composer.takeFocusRequest() { isFocused = true }
                    }
                    .accessibilityLabel("Message")
                    .onKeyPress(.return, phases: .down) { press in
                        handleReturn(press)
                    }
                if let context { ContextRing(info: context) }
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
        .photosPicker(isPresented: $isPickingPhotos, selection: $photos, matching: .images)
        .onChange(of: photos) { _, picked in
            guard !picked.isEmpty else { return }
            photos = []
            Task { await composer.attach(ImageSources.data(of: picked)) }
        }
        .fileImporter(
            isPresented: $isPickingFiles, allowedContentTypes: [.image],
            allowsMultipleSelection: true
        ) { result in
            guard case .success(let urls) = result else { return }
            Task { await composer.attach(ImageSources.data(of: urls)) }
        }
        #if os(macOS)
            .onWindowKeyDown { event in
                guard isFocused, isOnline,
                    event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                    event.charactersIgnoringModifiers == "v"
                else { return false }
                let images = ImageSources.clipboard()
                guard !images.isEmpty else { return false }
                Task { await composer.attach(images) }
                return true
            }
        #endif
    }

    private var attachMenu: some View {
        Menu {
            Button("Photo Library", systemImage: "photo.on.rectangle") { isPickingPhotos = true }
            Button("Choose File", systemImage: "folder") { isPickingFiles = true }
            Button("Paste Image", systemImage: "doc.on.clipboard") {
                let images = ImageSources.clipboard()
                Task { await composer.attach(images) }
            }
        } label: {
            Image(systemName: "plus.circle")
                .font(.title2)
                .frame(minWidth: 36, minHeight: 38)
                .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel("Attach image")
        .disabled(!isOnline)
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(composer.attachments) { attachment in
                    AttachmentThumbnail(data: attachment.data) {
                        composer.removeAttachment(attachment.id)
                    }
                }
                if composer.isPreparing {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 64, height: 64)
                }
            }
        }
    }

    private func send(_ action: Composer.Action) {
        guard isOnline, composer.canSend else { return }
        Task { await composer.submit(action, lastRow: lastRow) }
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
