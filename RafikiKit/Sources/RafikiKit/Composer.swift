import Connect
import Foundation
import Observation
import RafikiSDK
import SwiftProtobuf

/// The slash commands a message can carry. The daemon interprets them only in
/// a PROMPT, so a message that is one always goes as PROMPT.
public enum SlashCommand {
    private static let names: Set<String> = ["clear", "compact", "exit", "model"]

    /// Whether `text`, once trimmed, opens with one of the commands and ends
    /// there or continues with whitespace. Case matters.
    public static func isCommand(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return false }
        let name = trimmed.dropFirst().prefix { !$0.isWhitespace }
        return names.contains(String(name))
    }
}

/// The message box for one child: the draft, the messages on their way, the stop
/// and the error of the last attempt to stop or attach.
@MainActor @Observable
public final class Composer {
    public enum Action: Sendable {
        /// A STEER, which the daemon starts as a turn when the agent is idle.
        case send
        /// A PROMPT, queued for the agent.
        case queue
    }

    public let childID: String
    public var text: String
    public private(set) var attachments: [ImageAttachment] = []
    /// Images being read. Nothing is sent meanwhile, or it would go without them.
    private var preparing = 0
    /// The messages the transcript does not show yet, oldest first.
    public private(set) var outgoing: [OutgoingMessage] = []
    private var matcher = OutgoingMatcher()
    @ObservationIgnored private var lastSend: Task<Void, Never>?
    public private(set) var isStopping: Bool
    public private(set) var error: String?
    /// How many messages have been sent, so the transcript can go to the newest one.
    public private(set) var sentCount = 0
    /// Raised to ask the view that shows this composer to take the keyboard.
    public private(set) var focusRequests = 0
    /// A request no message box has taken yet, for one that is not on screen.
    @ObservationIgnored private var wantsFocus = false
    /// Replaced when a new session opens: the old client is shut down.
    public var client: RafikiClient

    public init(client: RafikiClient, childID: String) {
        self.client = client
        self.childID = childID
        self.text = ""
        self.isStopping = false
        self.error = nil
    }

    public func requestFocus() {
        focusRequests += 1
        wantsFocus = true
    }

    /// Whether the message box must take the keyboard. Each request is answered once.
    public func takeFocusRequest() -> Bool {
        defer { wantsFocus = false }
        return wantsFocus
    }

    private var hasText: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var isPreparing: Bool { preparing > 0 }

    /// There is text or an image, and nothing is being read.
    public var canSend: Bool {
        !isPreparing && (hasText || !attachments.isEmpty)
    }

    /// Adds images to the draft, in order. One that cannot be read is left out and reported.
    public func attach(_ originals: [Data]) async {
        guard !originals.isEmpty else {
            error = "There is no image to attach."
            return
        }
        preparing += 1
        defer { preparing -= 1 }
        error = nil
        let read = await Task.detached(priority: .userInitiated) {
            originals.compactMap(ImageAttachment.init(original:))
        }.value
        attachments += read
        if read.count < originals.count {
            error =
                originals.count == 1
                ? "That image could not be read." : "Some images could not be read."
        }
    }

    public func removeAttachment(_ id: ImageAttachment.ID) {
        attachments.removeAll { $0.id == id }
    }

    /// Moves the draft to `outgoing` and sends it, after the messages before it.
    /// `lastRow` is the last row of the transcript.
    public func submit(_ action: Action, lastRow: String? = nil) async {
        guard canSend else { return }
        let message = OutgoingMessage(
            id: UUID(), text: hasText ? text : "", images: attachments, state: .sending,
            action: action, after: lastRow)
        text = ""
        attachments = []
        error = nil
        outgoing.append(message)
        sentCount += 1
        await deliver(message)
    }

    /// Sends a failed message again, as the newest one.
    public func retry(_ id: OutgoingMessage.ID, lastRow: String? = nil) async {
        guard var message = takeFailed(id) else { return }
        message.state = .sending
        message.after = lastRow
        outgoing.append(message)
        sentCount += 1
        await deliver(message)
    }

    /// Puts a failed message back in the box, in front of what is there.
    public func edit(_ id: OutgoingMessage.ID) {
        guard let message = takeFailed(id) else { return }
        text = [message.text, text].filter { !$0.isEmpty }.joined(separator: "\n")
        attachments = message.images + attachments
        requestFocus()
    }

    public func discard(_ id: OutgoingMessage.ID) {
        _ = takeFailed(id)
    }

    /// Takes away the messages the transcript now shows, whatever became of their call.
    public func rowsChanged(_ rows: [DeliveredRow]) {
        guard !outgoing.isEmpty else { return }
        outgoing = matcher.undelivered(outgoing, in: rows)
    }

    /// Takes away the messages the daemon took more than `age` ago. For an agent that is
    /// idle: it has read them, and its transcript words them in a way that did not match.
    public func forgetSent(olderThan age: TimeInterval, now: Date = .now) {
        outgoing.removeAll { message in
            guard case .sent(let date) = message.state else { return false }
            return now.timeIntervalSince(date) >= age
        }
    }

    private func takeFailed(_ id: OutgoingMessage.ID) -> OutgoingMessage? {
        guard let index = outgoing.firstIndex(where: { $0.id == id }),
            case .failed = outgoing[index].state
        else { return nil }
        return outgoing.remove(at: index)
    }

    private func deliver(_ message: OutgoingMessage) async {
        let previous = lastSend
        let send = Task {
            await previous?.value
            await self.call(message)
        }
        lastSend = send
        await send.value
    }

    private func call(_ message: OutgoingMessage) async {
        let isCommand = SlashCommand.isCommand(message.text)
        let state: OutgoingMessage.State
        do {
            try await ComposerCalls.send(
                client: client, childID: childID,
                mode: message.action == .queue || isCommand ? .prompt : .steer,
                text: message.text, images: message.images)
            state = .sent(at: .now)
        } catch {
            state = .failed(Self.sendFailureMessage(error))
        }
        guard let index = outgoing.firstIndex(where: { $0.id == message.id }) else { return }
        // The daemon carries out a command itself, so no row will show it.
        if isCommand, case .sent = state {
            outgoing.remove(at: index)
        } else {
            outgoing[index].state = state
        }
    }

    /// Aborts the running turn with no blocks. The draft stays.
    public func stop() async {
        guard !isStopping else { return }
        isStopping = true
        error = nil
        defer { isStopping = false }
        do {
            try await ComposerCalls.abort(client: client, childID: childID)
        } catch {
            self.error = Self.stopFailureMessage(error)
        }
    }

    /// A call the daemon may have taken, or whose answer was lost before it
    /// came back: the connection dropped, the deadline passed, or the client
    /// was shut down while the call was in flight.
    private static func isUncertain(_ kind: RafikiError.Kind) -> Bool {
        kind == .unavailable || kind == .other(.deadlineExceeded) || kind == .other(.canceled)
    }

    private static func sendFailureMessage(_ error: any Error) -> String {
        if let rafiki = error as? RafikiError {
            if isUncertain(rafiki.kind) {
                return "This may have been sent. Check the conversation before you retry."
            }
            return rafiki.message
        }
        if error is CancellationError {
            return "The send was cancelled."
        }
        return error.localizedDescription
    }

    private static func stopFailureMessage(_ error: any Error) -> String {
        if let rafiki = error as? RafikiError {
            if isUncertain(rafiki.kind) {
                return "The stop may have been sent. Check the transcript before trying it again."
            }
            return rafiki.message
        }
        if error is CancellationError {
            return "The stop was cancelled."
        }
        return error.localizedDescription
    }
}

/// The unary calls, kept out of the main actor so their request closures are
/// not isolated to it.
private enum ComposerCalls {
    static func send(
        client: RafikiClient, childID: String, mode: Rafiki_V1_SendMode, text: String,
        images: [ImageAttachment]
    ) async throws {
        _ = try await client.call { control in
            await control.send(
                request: .with { request in
                    request.childID = childID
                    request.mode = mode
                    var blocks = images.map { image in
                        Rafiki_V1_ContentBlock.with { block in
                            block.image = .with {
                                $0.mediaType = image.mediaType
                                $0.data = image.data
                            }
                        }
                    }
                    if !text.isEmpty {
                        blocks.append(.with { $0.text = .with { $0.text = text } })
                    }
                    for index in blocks.indices { blocks[index].index = Int32(index) }
                    request.blocks = blocks
                })
        }
    }

    static func abort(client: RafikiClient, childID: String) async throws {
        _ = try await client.call { control in
            await control.send(
                request: .with { request in
                    request.childID = childID
                    request.mode = .abort
                })
        }
    }
}
