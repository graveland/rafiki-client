@preconcurrency import MarkdownUI
import RafikiKit

/// Parses raw agent markdown into `MarkdownContent`, with single newlines kept
/// as hard breaks.
enum MarkdownSource {
    /// Preprocesses and parses `raw` into renderable content.
    static func content(_ raw: String) -> MarkdownContent {
        MarkdownContent(MarkdownRules.hardBreaks(raw))
    }
}
