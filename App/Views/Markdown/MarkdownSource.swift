import Foundation
@preconcurrency import MarkdownUI

/// Parses raw agent markdown into `MarkdownContent`.
///
/// Single newlines become hard breaks, matching how agents write their replies.
/// cmark requires two trailing spaces for a hard break, so `hardBreaks` inserts
/// them before parsing.
enum MarkdownSource {

    /// Preprocesses and parses `raw` into renderable content.
    static func content(_ raw: String) -> MarkdownContent {
        MarkdownContent(hardBreaks(raw))
    }

    /// Appends two trailing spaces to lines that should hard-break.
    ///
    /// Lines are left alone inside a fenced code block, on blank lines or lines
    /// already followed by a blank line, on table rows, and on lines that
    /// already end in a break marker. A trailing hard break at the end of a
    /// paragraph is ignored by cmark, so lines before a heading, list or fence
    /// need no special case.
    static func hardBreaks(_ raw: String) -> String {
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
