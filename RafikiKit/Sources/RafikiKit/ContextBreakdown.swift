import Foundation
import Observation
import RafikiSDK

/// What filled an agent's last completed request, as the daemon measured it. Every token figure is
/// an estimate, shared out of the prompt the provider reported.
public struct ContextBreakdown: Equatable, Sendable {
    /// One kind of content in one section. A tools group is one MCP server, or the built-in set.
    public struct Part: Equatable, Sendable, Identifiable {
        /// The section it is in, as the daemon names it: "overhead" or "conversation".
        public let section: String
        public let kind: String
        /// The MCP server of a tools group. Empty for the other kinds.
        public let name: String
        public let title: String
        /// What the count counts, such as "181 tools".
        public let detail: String
        public let tokens: Int64
        /// This part's share of the prompt, 0 when the provider reported no prompt size.
        public let share: Double
        public let items: [Item]

        /// One part per section, kind and name, so a row keeps its place across answers.
        public var id: String { "\(section)/\(kind)/\(name)" }

        public var tokensText: String { ContextBreakdown.tokensText(tokens) }
    }

    /// One named part of a group: a tool, a skill or an instruction file.
    public struct Item: Equatable, Sendable, Identifiable {
        public let name: String
        public let title: String
        public let count: Int32
        public let bytes: Int64
        public let tokens: Int64

        public var id: String { name }

        public var tokensText: String { ContextBreakdown.tokensText(tokens) }
    }

    /// One of the largest single blocks of the conversation.
    public struct Largest: Equatable, Sendable, Identifiable {
        /// The message's ordinal as `GetHistory` numbers it.
        public let ordinal: Int32
        public let label: String
        public let title: String
        public let bytes: Int64
        public let tokens: Int64
        /// The entry's place in the answer, which is what makes the id unique.
        public let id: String

        public var tokensText: String { ContextBreakdown.tokensText(tokens) }

        /// The ordinal as the reader sees it, such as "#392".
        public var ordinalText: String { "#\(ordinal)" }
    }

    private static let overheadSection = "overhead"

    /// What the provider reported for the prompt, or 0 when it reported nothing.
    public let promptTokens: Int64
    /// What the request carried before any conversation.
    public let overheadTokens: Int64
    /// The model's context window, or 0 when it is not known.
    public let contextWindow: Int64
    /// The prompt size at which the daemon warns, or 0 when it does not warn or the window is not
    /// known.
    public let contextWarningTokens: Int64
    /// What the request carried before any conversation, in the daemon's order.
    public let overhead: [Part]
    /// What the conversation itself carried, in the daemon's order.
    public let conversation: [Part]
    public let largest: [Largest]
    /// The current overhead warning, or nil when there is none.
    public let warning: String?

    public init(_ response: Rafiki_V1_GetContextBreakdownResponse) {
        promptTokens = response.promptTokens
        overheadTokens = response.overheadTokens
        contextWindow = Int64(response.contextWindow)
        contextWarningTokens = response.contextWarningTokens
        let parts = response.groups.map { Part($0, prompt: response.promptTokens) }
        overhead = parts.filter { $0.section == Self.overheadSection }
        conversation = parts.filter { $0.section != Self.overheadSection }
        largest = response.largest.enumerated().map { Largest($1, at: $0) }
        warning = response.warning.isEmpty ? nil : response.warning
    }

    /// Room left in the window after the last prompt, or nil when either size is not known.
    public var freeSpace: Int64? {
        guard promptTokens > 0, contextWindow > 0 else { return nil }
        return max(0, contextWindow - promptTokens)
    }

    /// The free space as an estimate, such as "~690k", or nil when it is not known.
    public var freeSpaceText: String? { freeSpace.map(Self.tokensText) }

    /// What the request carried before any conversation, as an estimate, or nil when it carried
    /// nothing.
    public var overheadTotalText: String? {
        overheadTokens > 0 ? Self.tokensText(overheadTokens) : nil
    }

    /// Where the daemon's context warning fires, such as "Warning at 500k (50%)", or nil when the
    /// daemon does not warn or the window is not known. The threshold is a size of its own, not an
    /// estimate of what was sent, so it carries no "~".
    public var warningLine: String? {
        guard contextWarningTokens > 0, contextWindow > 0 else { return nil }
        let percent = Int((Double(contextWarningTokens) / Double(contextWindow) * 100).rounded())
        return "Warning at \(ContextUsage.short(contextWarningTokens)) (\(percent)%)"
    }

    /// Token figures are estimates, so they carry a "~".
    public static func tokensText(_ tokens: Int64) -> String { "~" + ContextUsage.short(tokens) }

    /// The kind's name for the reader. A tools group is one MCP server, so its name is the title;
    /// an unknown kind is shown as it comes from the daemon.
    static func title(kind: String, name: String) -> String {
        switch kind {
        case "tools": return name.isEmpty ? "tools" : name
        case "system": return "System prompt"
        case "skills": return "Skills listing"
        case "instructions": return "Instruction files"
        case "agent-types": return "Agent types"
        case "mcp-instructions": return "MCP instructions"
        case "hooks": return "Hooks"
        case "user": return "Your messages"
        case "agent": return "Agent text"
        case "thinking": return "Thinking"
        case "tool-calls": return "Tool calls"
        case "tool-results": return "Tool results"
        case "images": return "Images"
        case "summary": return "Compaction summary"
        case "notices": return "Notices"
        case "other": return "Other"
        default: return kind
        }
    }

    /// What the group's count counts. Only a tools group is titled by its name, so only it says
    /// what the number is of.
    static func detail(kind: String, count: Int32) -> String {
        guard kind == "tools" else { return "\(count)" }
        return count == 1 ? "1 tool" : "\(count) tools"
    }
}

extension ContextBreakdown.Part {
    init(_ group: Rafiki_V1_ContextGroup, prompt: Int64) {
        section = group.section
        kind = group.kind
        name = group.name
        title = ContextBreakdown.title(kind: group.kind, name: group.name)
        detail = ContextBreakdown.detail(kind: group.kind, count: group.count)
        tokens = group.tokens
        share = prompt > 0 ? Double(group.tokens) / Double(prompt) : 0
        items = group.items.map(ContextBreakdown.Item.init)
    }
}

extension ContextBreakdown.Item {
    init(_ item: Rafiki_V1_ContextItem) {
        name = item.name
        title = item.name.isEmpty ? "(unnamed)" : item.name
        count = item.count
        bytes = item.bytes
        tokens = item.tokens
    }
}

extension ContextBreakdown.Largest {
    /// `at` is the entry's place in the answer: a message can have several of the same kind, as
    /// parallel tool calls do, so neither the ordinal nor the label is unique.
    init(_ largest: Rafiki_V1_ContextLargest, at index: Int) {
        ordinal = largest.ordinal
        label = largest.label
        title = largest.label.isEmpty ? "(unnamed)" : largest.label
        bytes = largest.bytes
        tokens = largest.tokens
        id = "\(index)/\(largest.ordinal)/\(title)"
    }
}

/// Reads what fills one agent's context, and holds the answer of the newest load only.
@MainActor @Observable
public final class ContextBreakdownStore {
    public enum State: Equatable, Sendable {
        case loading
        case loaded(ContextBreakdown)
        case failed(String)
    }

    public private(set) var state: State = .loading

    private let client: RafikiClient
    /// Counts the loads, so an answer for an older one is dropped.
    @ObservationIgnored private var loads = 0
    @ObservationIgnored private var task: Task<Void, Never>?

    public init(client: RafikiClient) { self.client = client }

    isolated deinit { task?.cancel() }

    /// Starts a load for `childID`, replacing any that is running. The newest one is the one shown.
    public func load(childID: String) {
        loads += 1
        let mine = loads
        state = .loading
        task?.cancel()
        let client = client
        task = Task { @MainActor [weak self] in
            do {
                let response = try await Self.read(client, childID: childID)
                guard let self, mine == loads else { return }
                state = .loaded(ContextBreakdown(response))
            } catch {
                guard let self, mine == loads else { return }
                state = .failed(Self.text(error))
            }
        }
    }

    /// Why a load failed, in the words the person reads.
    nonisolated static func text(_ error: any Error) -> String {
        guard let rafiki = error as? RafikiError else {
            let described = error.localizedDescription
            return described.isEmpty ? fallback : described
        }
        switch rafiki.kind {
        case .other(.unimplemented):
            return "This server does not report context details. Update it to see them."
        default:
            return rafiki.message.isEmpty ? fallback : rafiki.message
        }
    }

    private nonisolated static let fallback = "The context details did not load."

    /// Kept off the main actor so the request closure is not isolated to it.
    private nonisolated static func read(_ client: RafikiClient, childID: String) async throws
        -> Rafiki_V1_GetContextBreakdownResponse
    {
        try await client.call {
            await $0.getContextBreakdown(
                request: .with { $0.childID = childID })
        }
    }
}
