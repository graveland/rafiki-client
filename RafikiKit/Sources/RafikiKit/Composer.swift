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

/// The message box for one child: the draft, the one send in flight, the stop
/// and the error of the last attempt.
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
    public private(set) var isSending: Bool
    public private(set) var isStopping: Bool
    public private(set) var error: String?
    /// How many messages have been sent, so the transcript can go to the newest one.
    public private(set) var sentCount = 0
    /// Raised to ask the view that shows this composer to take the keyboard.
    public private(set) var focusRequests = 0
    /// Replaced when a new session opens: the old client is shut down.
    public var client: RafikiClient

    public init(client: RafikiClient, childID: String) {
        self.client = client
        self.childID = childID
        self.text = ""
        self.isSending = false
        self.isStopping = false
        self.error = nil
    }

    public func requestFocus() {
        focusRequests += 1
    }

    /// Text is not blank and nothing is being sent.
    public var canSend: Bool {
        !isSending && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func submit(_ action: Action) async {
        guard canSend else { return }
        let sent = text
        let mode: Rafiki_V1_SendMode =
            action == .queue || SlashCommand.isCommand(sent) ? .prompt : .steer
        isSending = true
        error = nil
        defer { isSending = false }
        do {
            try await ComposerCalls.send(client: client, childID: childID, mode: mode, text: sent)
        } catch {
            self.error = Self.sendFailureMessage(error)
            return
        }
        sentCount += 1
        if text == sent {
            text = ""
        } else if text.hasPrefix(sent) {
            text.removeFirst(sent.count)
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
                return "The message may have been sent. Check the transcript before sending it again."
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
        client: RafikiClient, childID: String, mode: Rafiki_V1_SendMode, text: String
    ) async throws {
        _ = try await client.call { control in
            await control.send(
                request: .with { request in
                    request.childID = childID
                    request.mode = mode
                    var block = Rafiki_V1_ContentBlock()
                    block.index = 0
                    block.text = Rafiki_V1_TextBlock.with { $0.text = text }
                    request.blocks = [block]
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
