import Foundation

/// The label that protects an agent from being closed, and how it is read.
///
/// The daemon enforces it: `Close` refuses a protected child and the close sweep skips it, and
/// both name the label in the refusal. Only a user credential may write it, through `SetLabels`,
/// and a server that does not know it yet refuses the write, which is how a client tells.
public enum CloseProtection {
    public static let label = "rafiki/close-protection"
    /// Protected when the label reads `1`, the same convention as `rafiki/native-subagent`.
    public static let setValue = "1"

    public static func isProtected(_ labels: [String: String]) -> Bool {
        labels[label] == setValue
    }

    /// Why a protected agent is not closed. Nothing was stopped either.
    public static func refusal(_ title: String) -> String {
        "\(title) is protected from close. Choose Unprotect from close first. Nothing was stopped."
    }

    public static func keptSubagents(_ count: Int) -> String {
        count == 1
            ? "1 subagent stays, because it is protected from close."
            : "\(count) subagents stay, because they are protected from close."
    }

    /// What a sweep left alone, or nil when that is nothing.
    public static func keptExited(_ count: Int) -> String? {
        switch count {
        case 0: nil
        case 1: "1 exited agent stays, because it is protected from close."
        default: "\(count) exited agents stay, because they are protected from close."
        }
    }
}

/// What a stop or a close takes with it, as the daemon's `DescendantScope` names it.
public enum AgentScope: Sendable, Equatable {
    /// The target alone; its subagents are left as they are.
    case targetOnly
    /// Every descendant, deepest first, then the target.
    case targetAndDescendants
    /// Every descendant, leaving the target untouched.
    case descendantsOnly
    /// Close only: the descendants that already exited, leaving the target and every live
    /// descendant alone. A kill refuses it.
    case exitedDescendantsOnly
}
