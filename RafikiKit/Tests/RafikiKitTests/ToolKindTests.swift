import Testing

@testable import RafikiKit

@Suite struct ToolKindTests {
    @Test func theNameDecidesTheKind() {
        #expect(ToolKind(tool: "Bash") == .shell)
        #expect(ToolKind(tool: "mcp__rafiki__Bash") == .shell)
        #expect(ToolKind(tool: "mcp__rafiki__bash_output") == .shell)
        #expect(ToolKind(tool: "mcp__cachecache__read_file") == .read)
        #expect(ToolKind(tool: "mcp__rafiki__task_update") == .task)
        #expect(ToolKind(tool: "Task") == .agent)
        #expect(ToolKind(tool: "agent_spawn") == .agent)
        #expect(ToolKind(tool: "question_create") == .question)
        #expect(ToolKind(tool: "mcp__home__weather") == .other)
        #expect(ToolKind(tool: "") == .other)
    }

    @Test func onlyACommandHasNoIcon() {
        #expect(ToolKind.allCases.filter { $0.symbol == nil } == [.shell])
    }

    @Test func rafikisOwnToolsDropTheServer() {
        #expect(ToolKind.title("mcp__rafiki__Bash") == "Bash")
        #expect(ToolKind.title("mcp__cachecache__read_file") == "cachecache read_file")
        #expect(ToolKind.title("mcp__claude_ai_Docs__read") == "claude_ai_Docs read")
        #expect(ToolKind.title("bash") == "bash")
        #expect(ToolKind.title("mcp__broken") == "mcp__broken")
        #expect(ToolKind.title("mcp__broken__") == "mcp__broken__")
        #expect(ToolKind.title("") == "tool")
    }
}
