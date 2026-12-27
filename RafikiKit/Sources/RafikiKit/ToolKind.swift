import Foundation

/// What a tool does, as far as its name tells, which picks its icon in the transcript.
public enum ToolKind: String, CaseIterable, Sendable {
    case shell, read, edit, search, web, agent, memory, task, question, other

    /// Nil for a command: most calls are commands, so an icon on them sets nothing apart.
    public var symbol: String? {
        switch self {
        case .shell: nil
        case .read: "doc.text"
        case .edit: "square.and.pencil"
        case .search: "magnifyingglass"
        case .web: "globe"
        case .agent: "person.2"
        case .memory: "tray.full"
        case .task: "checklist"
        case .question: "questionmark.bubble"
        case .other: "wrench.adjustable"
        }
    }

    public init(tool: String) {
        let name = Self.bareName(tool)
        if let exact = Self.exact[name] {
            self = exact
        } else if let prefix = Self.prefixes.first(where: { name.hasPrefix($0.0) }) {
            self = prefix.1
        } else {
            self = .other
        }
    }

    private static let exact: [String: ToolKind] = [
        "bash": .shell, "shell": .shell,
        "read": .read, "read_file": .read, "notebookread": .read, "ls": .read,
        "edit": .edit, "write": .edit, "multiedit": .edit, "notebookedit": .edit,
        "lsp_rename": .edit, "lsp_replace_symbol": .edit,
        "grep": .search, "glob": .search, "find": .search, "toolsearch": .search,
        "webfetch": .web, "websearch": .web,
        "task": .agent, "agent": .agent,
        "recall": .memory, "recall_context": .memory, "compact": .memory,
        "todowrite": .task,
    ]

    private static let prefixes: [(String, ToolKind)] = [
        ("bash_", .shell), ("pymodule_", .shell), ("lsp_", .search), ("agent_", .agent),
        ("preset_", .agent), ("memory_", .memory), ("conversation_", .memory),
        ("task_", .task), ("question_", .question),
    ]

    /// The name to draw. An MCP tool arrives as `mcp__server__tool`; rafiki's own drop the
    /// server and others keep it in front.
    public static func title(_ tool: String) -> String {
        let (server, name) = split(tool)
        guard !name.isEmpty else { return "tool" }
        guard let server, server != "rafiki" else { return name }
        return "\(server) \(name)"
    }

    /// The tool's own name in lower case, without the server that an MCP tool names.
    static func bareName(_ tool: String) -> String {
        split(tool).name.lowercased()
    }

    private static func split(_ tool: String) -> (server: String?, name: String) {
        guard tool.hasPrefix("mcp__") else { return (nil, tool) }
        let rest = tool.dropFirst(5)
        guard let gap = rest.range(of: "__"), gap.upperBound < rest.endIndex else { return (nil, tool) }
        return (String(rest[..<gap.lowerBound]), String(rest[gap.upperBound...]))
    }
}
