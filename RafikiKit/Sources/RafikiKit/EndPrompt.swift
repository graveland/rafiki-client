/// The question the Mac asks before it stops or closes an agent: one key per answer, the answer
/// keys printed in the sentence, and any other key cancels.
///
/// It is the cockpit's `endAsk` (`pkg/tui/lifecycle.go`) worded the same way, so the letters a
/// person knows from `x` in the terminal mean the same here. The outcome is chosen from the row:
/// an exited agent is closed, anything else is stopped, and the answers name their own verb so
/// "o = stop only ebsstor" can never leave anyone guessing.
public struct EndPrompt: Equatable, Sendable {
    public enum Verb: Equatable, Sendable {
        case stop
        case close

        public var word: String {
            self == .stop ? "stop" : "close"
        }
    }

    public enum Answer: Equatable, Sendable {
        case themToo
        case onlyTarget
        case onlySubagents
        case onlyExitedSubagents
        case cancel
    }

    /// One printed answer: the key, what it says, and what it means.
    public struct Option: Equatable, Sendable {
        public let key: Character
        public let text: String
        public let answer: Answer
        /// Another key with the same answer, named first because it is the one that asked.
        public var again: Character?

        public var label: String { (again.map { "\($0) or " } ?? "") + "\(key) = \(text)" }

        func takes(_ key: Character) -> Bool { key == self.key || key == again }
    }

    /// What an answer runs: the verb it sends and the scope it sends it with.
    public struct Action: Equatable, Sendable {
        public let verb: Verb
        public let scope: AgentScope
    }

    /// A key press while the question is up.
    public struct Press: Equatable, Sendable {
        public let character: Character?
        public let isRepeat: Bool
        /// Command or Control is held, which makes it a menu's key.
        public let isShortcut: Bool
        public let hasOption: Bool

        public init(character: Character?, isRepeat: Bool, isShortcut: Bool, hasOption: Bool) {
            self.character = character
            self.isRepeat = isRepeat
            self.isShortcut = isShortcut
            self.hasOption = hasOption
        }
    }

    /// What a key press does to the question.
    public enum Reply: Equatable, Sendable {
        /// The question stays and the key is dropped.
        case wait
        /// The question goes and the key with it.
        case cancel
        /// The question goes and the key reaches the menu.
        case cancelAndPass
        case run(Action)
    }

    /// The agent list's key that raises the question. Pressed again it ends the agent alone, with
    /// or without subagents, as in the cockpit.
    public static let askingKey: Character = "x"

    public let agentID: String
    public let name: String
    public let verb: Verb
    /// Subagents still running. A stop takes only these.
    public let liveSubagents: Int
    /// Subagents that already exited. A close takes these too.
    public let exitedSubagents: Int

    public init(
        agentID: String, name: String, verb: Verb, liveSubagents: Int, exitedSubagents: Int
    ) {
        self.agentID = agentID
        self.name = name
        self.verb = verb
        self.liveSubagents = max(0, liveSubagents)
        self.exitedSubagents = max(0, exitedSubagents)
    }

    /// Builds the question for an agent, choosing the verb from its row: an exited agent is
    /// closed, anything else is stopped.
    public init(agent: Agent, liveSubagents: Int, exitedSubagents: Int) {
        self.init(
            agentID: agent.id, name: agent.title,
            verb: AgentRowText.isExited(agent) ? .close : .stop,
            liveSubagents: liveSubagents, exitedSubagents: exitedSubagents)
    }

    public var subagents: Int { liveSubagents + exitedSubagents }

    /// Whether the answers that take subagents along are offered: a close always takes them, a
    /// stop only when one is running.
    public var takesSubagents: Bool { verb == .close || liveSubagents > 0 }

    /// The answers, in the order they are printed. An agent with no subagents gets a plain yes.
    public var options: [Option] {
        var out: [Option] = []
        if subagents == 0 {
            out.append(Option(key: "y", text: verb.word, answer: .onlyTarget, again: Self.askingKey))
            return out
        }
        if takesSubagents {
            out.append(Option(key: "a", text: "\(verb.word) them too", answer: .themToo))
            out.append(onlyTarget)
            out.append(
                Option(key: "k", text: "\(verb.word) only its subagents", answer: .onlySubagents))
        } else {
            out.append(onlyTarget)
        }
        if exitedSubagents > 0 {
            out.append(
                Option(key: "e", text: "close only its exited ones", answer: .onlyExitedSubagents))
        }
        return out
    }

    private var onlyTarget: Option {
        Option(
            key: "o", text: "\(verb.word) only \(name)", answer: .onlyTarget, again: Self.askingKey)
    }

    /// The whole question as one sentence.
    public var text: String {
        "\(question) \(options.map(\.label).joined(separator: ", ")), any other key cancels"
    }

    /// What is asked, without the answers.
    public var question: String {
        guard subagents > 0 else { return "\(verb == .stop ? "Stop" : "Close") \(name)?" }
        var count = "\(subagents) \(subagents == 1 ? "subagent" : "subagents")"
        if exitedSubagents > 0 {
            count += exitedSubagents == subagents ? " (all exited)" : " (\(exitedSubagents) exited)"
        }
        return "\(name) has \(count):"
    }

    /// The answer `key` gives. Anything that is not one of the printed keys cancels.
    public func answer(for key: Character) -> Answer {
        options.first { $0.takes(key) }?.answer ?? .cancel
    }

    /// What a key press does. Only a fresh press of a printed letter answers: the repeat of the
    /// key that raised the question is not an answer, and neither is a menu's shortcut.
    public func reply(to press: Press) -> Reply {
        if press.isRepeat { return .wait }
        if press.isShortcut { return .cancelAndPass }
        guard !press.hasOption, let key = press.character, let action = action(for: key) else {
            return .cancel
        }
        return .run(action)
    }

    /// What `key` runs, or nil when it cancels.
    public func action(for key: Character) -> Action? {
        switch answer(for: key) {
        case .cancel:
            return nil
        case .themToo:
            return Action(verb: verb, scope: .targetAndDescendants)
        case .onlyTarget:
            return Action(verb: verb, scope: .targetOnly)
        case .onlySubagents:
            return Action(verb: verb, scope: .descendantsOnly)
        case .onlyExitedSubagents:
            // Closing what has already exited is its own act, independent of the target's verb:
            // a live coordinator survives an `e`.
            return Action(verb: .close, scope: .exitedDescendantsOnly)
        }
    }
}
