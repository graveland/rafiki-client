import Foundation
import RafikiSDK

extension ServerProfile {
    /// The name to show, falling back to the address when the name is blank.
    public var displayName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? url.absoluteString : name
    }
}

/// The wording of the epoch mismatch screen and the add-server check: both
/// epochs, which side is older and the rafiki release that fits this app. A missing daemon epoch means an older
/// daemon.
public enum EpochMismatchText {
    public static func summary(
        app: Int, daemon: Int?,
        version: String = BuildStamp(info: Bundle.main.infoDictionary ?? [:]).version
    ) -> String {
        if let daemon, daemon > app {
            return "This app is older than the server. Update the app, which is built for rafiki \(version)."
        }
        return "The server is older than this app. Update rafiki on the server to \(version)."
    }

    public static func appLine(_ app: Int) -> String {
        "App epoch \(app)"
    }

    public static func serverLine(_ daemon: Int?) -> String {
        guard let daemon else { return "Server epoch: none" }
        return "Server epoch \(daemon)"
    }

    public static func epochsPhrase(app: Int, daemon: Int?) -> String {
        guard let daemon else { return "App epoch \(app); the server sent no epoch." }
        return "App epoch \(app), server epoch \(daemon)."
    }

    public static func message(app: Int, daemon: Int?) -> String {
        "\(summary(app: app, daemon: daemon)) \(epochsPhrase(app: app, daemon: daemon))"
    }
}

/// What one ListChildren check of a server says about its address and token.
public enum ServerCheckOutcome: Equatable, Sendable {
    case ok
    case wrongToken
    /// The server could not be reached at all, so saving without a check is offered.
    case unreachable
    case epochMismatch(app: Int, daemon: Int?)
    case invalidToken
    case failed(String)

    /// The message to show for a check that did not pass, or nil on success.
    public var message: String? {
        switch self {
        case .ok:
            return nil
        case .wrongToken:
            return "The server refused the token. Check that it has not expired."
        case .unreachable:
            return "The server could not be reached. Check the address and that rafiki is running."
        case .epochMismatch(let app, let daemon):
            return EpochMismatchText.message(app: app, daemon: daemon)
        case .invalidToken:
            return "A token must be printable ASCII with no spaces."
        case .failed(let message):
            return message
        }
    }

    /// Whether the server may be saved without a passing check.
    public var canSaveAnyway: Bool {
        self == .unreachable
    }
}

/// One ListChildren on a temporary client, for checking an address and token
/// before saving them.
public enum ServerCheck {
    /// The token a save checks: a typed token when there is one; otherwise a
    /// stored token only while the endpoint stays the same. A stored token is
    /// never sent to another scheme, host or port.
    public static func tokenToCheck(typed: String, stored: String?, endpointMoved: Bool) -> String? {
        let cleaned = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty { return cleaned }
        guard !endpointMoved else { return nil }
        return stored
    }

    public static func run(address: URL, token: String) async -> ServerCheckOutcome {
        let clean: String
        do {
            clean = try TokenText.normalized(token)
        } catch {
            return .invalidToken
        }
        let client: RafikiClient
        do {
            client = try RafikiClient(baseURL: address, token: clean)
        } catch {
            return outcome(for: error)
        }
        defer { client.shutdown() }
        do {
            _ = try await client.call { control in
                await control.listChildren(request: Rafiki_V1_ListChildrenRequest())
            }
            return .ok
        } catch {
            return outcome(for: error)
        }
    }

    public static func outcome(for error: any Error) -> ServerCheckOutcome {
        if error is CancellationError { return .failed("The check was cancelled.") }
        if let rafiki = error as? RafikiError {
            switch rafiki.kind {
            case .unauthenticated:
                return .wrongToken
            case .epochMismatch(let daemon):
                return .epochMismatch(app: RafikiProtocol.epoch, daemon: daemon)
            default:
                if rafiki.isRetryable { return .unreachable }
                let message = rafiki.message.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failed(message.isEmpty ? "The server refused the check." : message)
            }
        }
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(message.isEmpty ? "The check failed." : message)
    }
}

/// Whether two addresses point at the same server. A different scheme, host or
/// effective port is another server; the path is not part of it.
public enum ServerEndpoint {
    public static func moved(from old: URL, to new: URL) -> Bool {
        !same(old, new)
    }

    public static func same(_ first: URL, _ second: URL) -> Bool {
        endpoint(first) == endpoint(second)
    }

    private struct Endpoint: Equatable {
        let scheme: String?
        let host: String?
        let port: Int?
    }

    private static func endpoint(_ url: URL) -> Endpoint {
        let scheme = url.scheme?.lowercased()
        let port: Int?
        if let explicit = url.port {
            port = explicit
        } else if scheme == "https" {
            port = 443
        } else if scheme == "http" {
            port = 80
        } else {
            port = nil
        }
        return Endpoint(scheme: scheme, host: url.host()?.lowercased(), port: port)
    }
}

/// What a browser sign-in token may be kept for after the address changes.
public enum ServerBrowserSignIn {
    /// A browser result taken for `resultAddress` applies to `currentAddress`
    /// only when both name the same scheme, host and port.
    public static func applies(resultAddress: URL?, currentAddress: URL?) -> Bool {
        guard let resultAddress, let currentAddress else { return false }
        return ServerEndpoint.same(resultAddress, currentAddress)
    }

    /// Whether a token that equals `browserToken` must be cleared when the
    /// address moves from `previous` to `next`. It clears when the scheme, host
    /// or port changes, or when the new text is not an address.
    public static func clearsToken(
        previous: URL?, next: URL?, token: String, browserToken: String?
    ) -> Bool {
        guard let browserToken, !browserToken.isEmpty, token == browserToken else { return false }
        guard let previous, let next else { return true }
        return ServerEndpoint.moved(from: previous, to: next)
    }
}

/// The text an agent row draws: the state symbol and its label, what the agent
/// waits on or says, and its cost.
public enum AgentRowText {
    public static func symbol(for agent: Agent) -> String {
        switch agent.display {
        case .working:
            return "play.circle.fill"
        case .waiting:
            return agent.needsOperator ? "hand.raised.fill" : "hourglass"
        case .failed:
            return "exclamationmark.triangle.fill"
        case .idle:
            return "pause.circle"
        case .exited:
            return "stop.circle"
        }
    }

    public static func accessibilityLabel(for agent: Agent) -> String {
        switch agent.display {
        case .working:
            return "Working"
        case .waiting:
            if agent.needsOperator { return "Waiting on you" }
            if RateLimitPause.resumeAt(for: agent) != nil { return "Rate limited" }
            return agent.waitingOn.isEmpty ? "Waiting" : "Waiting on \(agent.waitingOn)"
        case .failed:
            return "Failed"
        case .idle:
            return "Idle"
        case .exited:
            return "Exited"
        }
    }

    /// What the agent waits on while waiting, else its one-line message.
    public static func detail(for agent: Agent, now: Date = .now) -> String {
        if agent.display == .waiting {
            if agent.needsOperator { return "Waiting on you" }
            if let resumeAt = RateLimitPause.resumeAt(for: agent) {
                return RateLimitPause.summary(resumeAt: resumeAt, now: now)
            }
            if !agent.waitingOn.isEmpty { return "Waiting on \(agent.waitingOn)" }
        }
        return agent.message
    }

    /// What a waiting agent waits for, in a sentence for the line above the message box. Nil when
    /// it does not wait, and for a rate limit, which has a line of its own. `busy` are the agents
    /// below it that still have work, and `jobs` is how many jobs its transcript shows.
    public static func waiting(for agent: Agent, busy: [Agent], jobs: Int = 0) -> String? {
        guard agent.display == .waiting, RateLimitPause.resumeAt(for: agent) == nil else { return nil }
        switch agent.waitingOn {
        case "question": return "Waiting for your answer"
        case "operator": return "Over budget. Raise the budget in Edit to continue."
        case "job":
            return jobs > 1 ? "Waiting for \(jobs) background jobs" : "Waiting for a background job"
        case "schedule": return "Waiting for a scheduled wakeup"
        case "events": return "Waiting for queued events"
        case "children":
            switch busy.count {
            case 0: return "Waiting for a subagent"
            case 1: return "Waiting for \(busy[0].title)"
            default: return "Waiting for \(busy.count) subagents"
            }
        case "": return "Waiting"
        default: return "Waiting for \(agent.waitingOn)"
        }
    }

    /// Why the agent failed, or nil when it has not.
    public static func failure(for agent: Agent) -> String? {
        guard agent.display == .failed else { return nil }
        return agent.message.isEmpty ? "The last turn failed." : agent.message
    }

    /// The spend in USD, or nil when nothing has reported a cost.
    public static func costText(_ cost: Double?) -> String? {
        guard let cost else { return nil }
        return String(format: "$%.2f", cost)
    }

    public static func isWorking(_ agent: Agent) -> Bool {
        agent.display == .working
    }

    public static func isExited(_ agent: Agent) -> Bool {
        agent.display == .exited
    }
}

/// The wording of the stop and close confirmations.
public enum AgentActionText {
    public static func subagentPhrase(_ count: Int) -> String {
        count == 1 ? "1 subagent" : "\(count) subagents"
    }

    public static func stopTitle(_ agent: Agent) -> String {
        "Stop \(agent.title)?"
    }

    public static func stopMessage(_ agent: Agent, subagentCount: Int) -> String {
        subagentCount > 0
            ? "\(agent.title) has \(subagentPhrase(subagentCount))."
            : "This stops \(agent.title)."
    }

    public static func stopOnly(_ agent: Agent) -> String {
        "Stop \(agent.title)"
    }

    public static func stopWithSubagents(_ agent: Agent, subagentCount: Int) -> String {
        "Stop \(agent.title) and its \(subagentPhrase(subagentCount))"
    }

    public static func clearTitle(_ agent: Agent) -> String {
        "Clear the conversation of \(agent.title)?"
    }

    public static let clearMessage =
        "The agent starts again with nothing remembered. The daemon keeps the old messages."

    public static func closeTitle(_ agent: Agent) -> String {
        "Close \(agent.title)?"
    }

    public static func closeMessage(_ agent: Agent, subagentCount: Int) -> String {
        subagentCount > 0
            ? "\(agent.title) has \(subagentPhrase(subagentCount))."
            : "This closes \(agent.title)."
    }

    public static func closeOnly(_ agent: Agent) -> String {
        "Close \(agent.title)"
    }

    public static func closeWithSubagents(_ agent: Agent, subagentCount: Int) -> String {
        "Close \(agent.title) and its \(subagentPhrase(subagentCount))"
    }
}

/// The wording of the sign-out and remove confirmations.
public enum ServerActionText {
    public static func signOutTitle(_ server: ServerProfile) -> String {
        "Sign out of \(server.displayName)?"
    }

    public static func signOutMessage(_ server: ServerProfile) -> String {
        "Signing out wipes the cached agents, questions and transcripts for "
            + "\(server.displayName) and deletes its token. The server stays saved."
    }

    public static func removeTitle(_ server: ServerProfile) -> String {
        "Remove \(server.displayName)?"
    }

    public static func removeMessage(_ server: ServerProfile) -> String {
        "Removing deletes \(server.displayName), its token and its cache."
    }

    public static func moveTitle(_ server: ServerProfile) -> String {
        "Move \(server.displayName) to a new address?"
    }

    public static func moveMessage(_ server: ServerProfile) -> String {
        "The token, cache, composer drafts and spawn form for \(server.displayName) will be discarded."
    }
}

/// The message of a store's other failure, which the gate screen does not show.
public enum SessionProblemText {
    /// The text to show for a problem, or nil when no banner is needed.
    public static func message(_ problem: SessionProblem?) -> String? {
        guard case .other(let error) = problem else { return nil }
        let text = error.message.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "The server reported an error." : text
    }
}

/// The age of drawn cached data.
public enum CachedAge {
    public static func text(since date: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "just now" }
        let minutes = seconds / 60
        if minutes < 60 { return plural(minutes, "minute") + " ago" }
        let hours = minutes / 60
        if hours < 24 { return plural(hours, "hour") + " ago" }
        let days = hours / 24
        return plural(days, "day") + " ago"
    }

    public static func line(cachedAt: Date, now: Date) -> String {
        "Offline. Showing cached data from \(text(since: cachedAt, now: now))."
    }

    private static func plural(_ count: Int, _ word: String) -> String {
        "\(count) \(word)\(count == 1 ? "" : "s")"
    }
}
