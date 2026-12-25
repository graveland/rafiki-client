import Foundation

/// The markdown rules that agent output has to satisfy before the app draws it.
public enum MarkdownRules {
    /// Only web links may be opened from agent output.
    public static func allowsLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// Appends two trailing spaces to lines that should hard-break, matching
    /// how agents write single newlines.
    ///
    /// Lines are left alone inside a fenced code block, on blank lines or lines
    /// already followed by a blank line, on table rows, and on lines that
    /// already end in a break marker. A trailing hard break at the end of a
    /// paragraph is ignored by cmark, so lines before a heading, list or fence
    /// need no special case.
    public static func hardBreaks(_ raw: String) -> String {
        var lines = raw.components(separatedBy: "\n")
        var inFence = false

        for index in lines.indices {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                continue
            }
            guard !inFence, !trimmed.isEmpty, !trimmed.hasPrefix("|") else { continue }
            guard index + 1 < lines.count else { continue }

            let next = lines[index + 1].trimmingCharacters(in: .whitespaces)
            guard !next.isEmpty else { continue }
            guard !line.hasSuffix("  "), !line.hasSuffix("\\") else { continue }

            lines[index] = line + "  "
        }

        return lines.joined(separator: "\n")
    }
}
