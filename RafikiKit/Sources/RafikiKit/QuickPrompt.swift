import Connect
import Foundation
import Observation
import RafikiSDK
import SwiftProtobuf

/// The hotkey prompt's state: the target agent, the one line of text and the
/// single send. It sends once and never retries.
@MainActor @Observable
public final class QuickPrompt {
    /// The agent the prompt goes to. A fresh prompt starts on the last agent
    /// viewed, when there is one.
    public var targetID: String?
    public var text: String
    /// The client of the active session. The app sets it for each new session;
    /// while it is nil nothing is sent and the text stays.
    public var client: RafikiClient?
    public private(set) var isSending: Bool
    public private(set) var error: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var generation = 0

    /// The key the last agent viewed is stored under.
    public static let lastViewedKey = "quickPromptLastViewedAgent"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.targetID = Self.lastViewed(defaults: defaults)
        self.text = ""
        self.client = nil
        self.isSending = false
        self.error = nil
    }

    /// Records the agent whose transcript is on screen, so the next quick
    /// prompt starts on it. Pass nil when no agent is open.
    public static func rememberViewed(_ agentID: String?, defaults: UserDefaults = .standard) {
        if let agentID, !agentID.isEmpty {
            defaults.set(agentID, forKey: Self.lastViewedKey)
        } else {
            defaults.removeObject(forKey: Self.lastViewedKey)
        }
    }

    /// The last agent viewed, as recorded by `rememberViewed`.
    public static func lastViewed(defaults: UserDefaults = .standard) -> String? {
        guard let raw = defaults.string(forKey: Self.lastViewedKey), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    /// Points the prompt at the last agent viewed, the default target.
    public func useLastViewedTarget() {
        targetID = Self.lastViewed(defaults: defaults)
    }

    /// Points the prompt at the last agent viewed only while its text is
    /// blank. Typed text keeps the chosen target.
    public func useLastViewedTargetIfBlank() {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        useLastViewedTarget()
    }

    /// Whether a quick prompt may become an open spawn form's prompt: only an
    /// unspawned form whose prompt is blank.
    public static func canSetSpawnPrompt(formPrompt: String, spawned: Bool) -> Bool {
        !spawned && formPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Clears the text, error and target when the prompt's server closes
    /// without a replacement.
    public func clear() {
        generation += 1
        text = ""
        error = nil
        targetID = nil
    }

    /// The agents the prompt can target: the top level of the tree, still
    /// running, and not a script. In the order the rail draws them.
    public func candidates(in tree: AgentTree) -> [Agent] {
        tree.rows(collapsed: [])
            .filter { row in
                row.depth == 0 && row.agent.display != .exited && row.agent.kind != "script"
            }
            .map(\.agent)
    }

    /// Clears a target that is no longer a candidate: exited, removed from the
    /// tree, or a script.
    public func dropUnavailableTarget(in tree: AgentTree) {
        guard let targetID else { return }
        if !candidates(in: tree).contains(where: { $0.id == targetID }) {
            self.targetID = nil
        }
    }

    /// Text is not blank and nothing is being sent.
    public var canSend: Bool {
        !isSending && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Sends the text once. Returns true only when the daemon accepted it; on
    /// any failure the text and the error stay, and nothing is retried.
    @discardableResult
    public func submit() async -> Bool {
        guard canSend else { return false }
        guard let targetID, !targetID.isEmpty else {
            error = "Choose an agent to send to."
            return false
        }
        guard let client else {
            error = "No server is connected."
            return false
        }
        let sent = text
        let mode: Rafiki_V1_SendMode = SlashCommand.isCommand(sent) ? .prompt : .steer
        let sentGeneration = generation
        isSending = true
        error = nil
        defer { isSending = false }
        do {
            try await QuickPromptCalls.send(
                client: client, childID: targetID, mode: mode, text: sent)
        } catch {
            guard generation == sentGeneration else { return false }
            self.error = Self.sendFailureMessage(error)
            return false
        }
        guard generation == sentGeneration else { return false }
        if text == sent {
            text = ""
        } else if text.hasPrefix(sent) {
            text.removeFirst(sent.count)
        }
        return true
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
}

/// The unary call, kept out of the main actor so its request closure is not
/// isolated to it.
private enum QuickPromptCalls {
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
}
