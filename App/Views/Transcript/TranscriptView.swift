import RafikiKit
import RafikiSDK
import SwiftUI

/// One child's transcript with its composer.
///
/// The list follows new blocks while the bottom is on screen. Scrolled up, it
/// stays put and offers a way back to the newest. Reaching the top loads an
/// older page; a failure there shows a retry row.
struct TranscriptView: View {
    let session: TranscriptSession
    let composer: Composer
    let isOnline: Bool
    let isExited: Bool
    let isWorking: Bool
    let isCompacting: Bool
    let isReadOnly: Bool
    let failure: String?
    let resumesAt: Date?
    let waiting: Waiting?
    let tasks: ConversationTasks?
    let context: ContextInfo?
    let onResume: () -> Void

    init(
        session: TranscriptSession, composer: Composer, isOnline: Bool,
        isExited: Bool, isWorking: Bool, isCompacting: Bool, isReadOnly: Bool, failure: String?,
        resumesAt: Date?, waiting: Waiting?, tasks: ConversationTasks?, context: ContextInfo?,
        onResume: @escaping () -> Void
    ) {
        self.session = session
        self.composer = composer
        self.isOnline = isOnline
        self.isExited = isExited
        self.isWorking = isWorking
        self.isCompacting = isCompacting
        self.isReadOnly = isReadOnly
        self.failure = failure
        self.resumesAt = resumesAt
        self.waiting = waiting
        self.tasks = tasks
        self.context = context
        self.onResume = onResume
    }

    var body: some View {
        TranscriptScreen(
            childID: session.childID,
            blocks: session.transcript.blocks.filter {
                TranscriptFormat.isShown(injectedKind: $0.injectedKind)
            },
            phase: session.phase,
            hasOlder: session.transcript.hasOlder,
            isLoadingOlder: session.isLoadingOlder,
            loadOlder: { try await session.loadOlder() },
            composer: composer,
            isOnline: isOnline,
            isExited: isExited,
            isWorking: isWorking,
            isCompacting: isCompacting,
            isReadOnly: isReadOnly,
            failure: failure,
            resumesAt: resumesAt,
            waiting: waiting,
            context: context,
            onResume: onResume,
            tasks: tasks)
    }
}

private struct ForkHereButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.triangle.branch")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, 8)
        .help("Fork from here")
        .accessibilityLabel("Fork from here")
    }
}

struct TranscriptScreen<Block: TranscriptRowContent>: View {
    let childID: String
    let blocks: [Block]
    let phase: TranscriptSession.Phase
    let hasOlder: Bool
    let isLoadingOlder: Bool
    let loadOlder: () async throws -> Void
    let composer: Composer
    let isOnline: Bool
    let isExited: Bool
    let isWorking: Bool
    let isCompacting: Bool
    let isReadOnly: Bool
    let failure: String?
    let resumesAt: Date?
    let waiting: Waiting?
    let context: ContextInfo?
    let onResume: () -> Void
    /// The row to start at instead of the newest.
    var opensAt: String?
    /// Reads what comes after the last row, when that is not the newest.
    var loadNewer: (() async -> Void)?
    /// Starts a new agent that continues from a row. Rows that can offer it do when it is set.
    var onFork: ((String) -> Void)?
    var tasks: ConversationTasks?

    @State private var following = true
    @State private var window = TranscriptWindow()
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var hasNewMessages = false
    @State private var isAway = false
    @State private var topVisible = false
    @State private var olderError: String?
    /// The row to show next, from a link to it.
    @State private var jumpTo: String?
    @State private var thinkingMemory = ThinkingMemory()

    private var showsStop: Bool {
        TranscriptFormat.showsStop(
            isReadOnly: isReadOnly,
            isWorking: isWorking,
            lastBlockIsPartial: blocks.last?.isPartial ?? false,
            anyToolRunning: blocks.contains(where: \.hasRunningTool))
    }

    private var thinkingRows: [OpenThinking.Row] {
        blocks.map {
            OpenThinking.Row(id: $0.id, isAssistant: $0.kind == .assistant, isPartial: $0.isPartial)
        }
    }

    private var lastAssistant: Block? { blocks.last { $0.kind == .assistant } }

    private var activity: String {
        let streamed = blocks.last.flatMap { $0.isPartial ? $0 : nil }
        return TranscriptFormat.activity(
            isCompacting: isCompacting, openTools: lastAssistant?.openTools ?? [],
            queued: lastAssistant?.queuedTools ?? 0,
            text: streamed?.text ?? "", thinking: streamed?.thinking ?? "")
    }

    private var ids: [String] { blocks.map(\.id) }

    private var deliveredRows: [DeliveredRow] {
        blocks.map {
            DeliveredRow(id: $0.id, isUser: $0.kind == .user, text: $0.text, hasImages: $0.hasImages)
        }
    }

    /// Changes when a row is added or replaced. Two ids, because a streamed block can settle in
    /// the update that starts the next one.
    private var rowsKey: [String] {
        ["\(blocks.count)"] + blocks.suffix(2).map(\.id)
    }

    private var bottomFingerprint: String {
        blocks.last?.changeKey ?? ""
    }

    var body: some View {
        let _ = thinkingMemory.rowsChanged(thinkingRows)
        VStack(spacing: 0) {
            // A scroll view that touches the bar draws its text behind the title and buttons.
            Divider()
            phaseBanner
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Color.clear
                            .frame(height: 1)
                            .onGeometryChange(for: Bool.self) { geometry in
                                geometry.frame(in: .named("transcript")).minY >= 0
                            } action: { visible in
                                topVisible = visible
                            }
                        olderRow(using: proxy)
                        ForEach(blocks[window.start(in: ids)...]) { block in
                            TranscriptBlockRow(
                                block: block, childID: childID,
                                isAwaited: isWorking && block.id == lastAssistant?.id,
                                thinking: thinkingMemory,
                                revealThinking: {
                                    following = false
                                    proxy.scrollTo(ThinkingMemory.anchor(block.id), anchor: .top)
                                }
                            )
                            .equatable()
                            .overlay(alignment: .bottomTrailing) {
                                if let onFork, block.canFork { ForkHereButton { onFork(block.id) } }
                            }
                            .id(block.id)
                        }
                        ForEach(composer.outgoing) { message in
                            OutgoingRow(
                                message: message, isOnline: isOnline,
                                retry: { Task { await composer.retry(message.id, lastRow: ids.last) } },
                                edit: { composer.edit(message.id) },
                                discard: { composer.discard(message.id) })
                        }
                        if let loadNewer { newerRow(loadNewer) }
                    }
                    .padding(.vertical, 12)
                }
                .coordinateSpace(name: "transcript")
                .scrollPosition($position)
                .defaultScrollAnchor(.bottom)
                .onScrollGeometryChange(for: TranscriptScroll.self) { geometry in
                    TranscriptScroll(
                        visibleBottom: geometry.visibleRect.maxY,
                        viewportHeight: geometry.visibleRect.height,
                        contentHeight: geometry.contentSize.height)
                } action: { old, new in
                    following = TranscriptScroll.follows(following, from: old, to: new)
                    if new.isAtBottom {
                        hasNewMessages = false
                    }
                    let away = new.isAway(following: following)
                    if away != isAway { isAway = away }
                }
                .onChange(of: rowsKey, initial: true) { _, _ in
                    window.rowsChanged(ids, following: following)
                    composer.rowsChanged(deliveredRows)
                }
                .onChange(of: composer.sentCount) { _, _ in
                    following = true
                    hasNewMessages = false
                    position.scrollTo(edge: .bottom)
                }
                .onChange(of: bottomFingerprint) { _, _ in
                    if following {
                        position.scrollTo(edge: .bottom)
                    } else {
                        hasNewMessages = true
                    }
                }
                .onAppear {
                    if let opensAt { jumpTo = opensAt }
                }
                .onChange(of: jumpTo) { _, id in
                    guard let id else { return }
                    jumpTo = nil
                    guard window.reveal(id, in: ids) else { return }
                    following = false
                    Task { @MainActor in
                        // The row has a place only once it is laid out.
                        await Task.yield()
                        proxy.scrollTo(id, anchor: .top)
                    }
                }
                .onChange(of: topVisible) { _, visible in
                    if visible {
                        loadOlderPage(using: proxy)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if isAway || hasNewMessages {
                        NewestButton(hasNewMessages: hasNewMessages) {
                            hasNewMessages = false
                            following = true
                            withAnimation(.easeOut(duration: 0.2)) {
                                position.scrollTo(edge: .bottom)
                            }
                        }
                        .transition(.opacity)
                    }
                }
            }
            if let tasks, let line = tasks.line { TaskLine(text: line, tasks: tasks) }
            if isWorking, isOnline { ActivityLine(text: activity) }
            if let waiting, isOnline {
                WaitingLine(waiting: waiting) { callID in
                    jumpTo = blocks.first { $0.toolCallIDs.contains(callID) }?.id
                }
            }
            if let resumesAt { RateLimitBanner(resumeAt: resumesAt) }
            if let failure {
                Text(failure)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .lineLimit(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.top, 6)
            }
            if !isReadOnly {
                if isExited {
                    resumeBar
                } else {
                    ComposerBar(
                        composer: composer, isOnline: isOnline, showsStop: showsStop,
                        lastRow: ids.last, context: context)
                }
            }
        }
        .task(id: "\(isWorking) \(composer.outgoing.count)") {
            guard !isWorking, !composer.outgoing.isEmpty else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { composer.forgetSent(olderThan: 8) }
        }
        .onDrop(of: [.image], isTargeted: nil) { providers in
            guard isOnline, !isReadOnly, !isExited else { return false }
            let loads = ImageSources.load(providers)
            Task { await composer.attach(ImageSources.data(of: loads)) }
            return true
        }
    }

    @ViewBuilder
    private var phaseBanner: some View {
        switch phase {
        case .refreshing:
            statusLine("Refreshing", isFailure: false)
        case .reconnecting:
            statusLine("Reconnecting", isFailure: false)
        case .failed(let error):
            statusLine(error.message, isFailure: true)
        case .stopped, .live:
            EmptyView()
        }
    }

    private func statusLine(_ text: String, isFailure: Bool) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(isFailure ? Color.red : Color.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
            .padding(.vertical, 6)
    }

    private var resumeBar: some View {
        HStack(spacing: 8) {
            Button("Resume", action: onResume)
                .buttonStyle(.borderedProminent)
                .disabled(!isOnline)
            if !isOnline {
                Text("Offline")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func newerRow(_ load: @escaping () async -> Void) -> some View {
        Button("Show the rest of the conversation") {
            // The reader goes on from here, not from the new end.
            following = false
            Task { await load() }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func olderRow(using proxy: ScrollViewProxy) -> some View {
        if let failure = olderError {
            HStack(spacing: 8) {
                Text(failure)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Button("Retry") {
                    olderError = nil
                    loadOlderPage(using: proxy)
                }
                .font(.footnote)
            }
            .frame(maxWidth: .infinity, alignment: .center)
        } else if isLoadingOlder {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    /// Shows older rows above the first one, which stays where it is. The first layout has the
    /// top in view for a moment, before the list goes to its end, and that asks for nothing.
    private func loadOlderPage(using proxy: ScrollViewProxy) {
        guard !following, !isLoadingOlder, olderError == nil else { return }
        let anchor = blocks.isEmpty ? nil : ids[window.start(in: ids)]
        Task { @MainActor in
            do {
                if !window.showOlder(ids) {
                    guard hasOlder else { return }
                    try await loadOlder()
                    olderError = nil
                    _ = window.showOlder(ids)
                }
                if let anchor, topVisible {
                    await Task.yield()
                    proxy.scrollTo(anchor, anchor: .top)
                }
            } catch is CancellationError {
            } catch {
                olderError = (error as? RafikiError)?.message ?? error.localizedDescription
            }
        }
    }
}

/// The way back to the newest row, filled when something new came in below.
private struct NewestButton: View {
    let hasNewMessages: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.down")
                .font(.body.weight(.semibold))
                .foregroundStyle(hasNewMessages ? Color.white : Color.primary)
                .frame(width: 36, height: 36)
                .background {
                    // Opaque and outlined, to stand apart from a message of any colour below it.
                    Circle()
                        .fill(hasNewMessages ? AnyShapeStyle(.tint) : AnyShapeStyle(.background))
                        .shadow(radius: 3)
                }
                .overlay {
                    Circle().strokeBorder(
                        hasNewMessages ? Color.white.opacity(0.9) : Color.secondary, lineWidth: 1)
                }
                .padding(8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hasNewMessages ? "New messages" : "Go to the newest message")
        .help(hasNewMessages ? "New messages" : "Go to the newest message")
    }
}

@MainActor
private func previewComposer() -> Composer {
    let client = try! RafikiClient(baseURL: URL(string: "https://preview.invalid")!, token: nil)
    return Composer(client: client, childID: "preview")
}

#Preview("Transcript: partial block") {
    TranscriptScreen(
        childID: "preview",
        blocks: [
            DisplayBlock(
                id: "u1", kind: .user, text: "How does the stream reconnect?", thinking: "",
                images: [], toolCalls: [], injectedKind: nil, isPartial: false),
            DisplayBlock(
                id: "partial", kind: .assistant,
                text:
                    "The stream reconnects with a **backoff** that doubles on every failed attempt until it reaches",
                thinking: "Checking the backoff cap and jitter.", images: [], toolCalls: [],
                injectedKind: nil, isPartial: true),
        ],
        phase: .live, hasOlder: false, isLoadingOlder: false, loadOlder: {},
        composer: previewComposer(), isOnline: true, isExited: false, isWorking: true, isCompacting: false,
        isReadOnly: false, failure: nil, resumesAt: nil, waiting: nil, context: nil, onResume: {})
}

#Preview("Transcript: failure") {
    TranscriptScreen(
        childID: "preview",
        blocks: [
            DisplayBlock(
                id: "a1", kind: .assistant,
                text: "The last answer is still readable while the session is down.",
                thinking: "", images: [], toolCalls: [], injectedKind: nil, isPartial: false)
        ],
        phase: .failed(RafikiError(.unauthenticated, message: "Your sign-in has expired. Sign in again.")),
        hasOlder: false, isLoadingOlder: false, loadOlder: {},
        composer: previewComposer(), isOnline: false, isExited: false, isWorking: false, isCompacting: false,
        isReadOnly: false, failure: nil, resumesAt: nil, waiting: nil, context: nil, onResume: {})
}
