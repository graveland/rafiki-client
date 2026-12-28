@preconcurrency import MarkdownUI
import RafikiKit
import SwiftUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// Opens only web links from agent output. Any other scheme is discarded.
enum ChatLinks {
    static func open(_ url: URL) -> OpenURLAction.Result {
        guard MarkdownRules.allowsLink(url) else {
            return .discarded
        }
        Task { @MainActor in
            #if os(macOS)
                _ = NSWorkspace.shared.open(url)
            #else
                _ = await UIApplication.shared.open(url)
            #endif
        }
        return .handled
    }
}

/// Draws the address of an image in agent output and never fetches it. Agent
/// output is not trusted, and a fetch would tell a third party it was read.
struct ChatImageProvider: ImageProvider {
    func makeImage(url: URL?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "photo")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(url?.absoluteString ?? "Image")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
        }
        .padding(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4]))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(url?.absoluteString ?? "Image")
    }
}

/// Never fetches an inline image either. A symbol stands in for it.
struct ChatInlineImageProvider: InlineImageProvider {
    func image(with url: URL, label: String) async throws -> Image {
        Image(systemName: "photo")
    }
}

/// A message as its texts and tables, one below the other.
private struct MarkdownSurface: View {
    let document: ChatDocument

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(document.pieces.enumerated()), id: \.offset) { _, piece in
                switch piece {
                case .text(let blocks): ChatBlocksText(blocks: blocks)
                case .table(let markdown): ChatTable(markdown: markdown)
                }
            }
        }
    }
}

private struct ChatTable: View {
    let markdown: String

    var body: some View {
        Markdown(markdown)
            .markdownTheme(.chat)
            .markdownImageProvider(ChatImageProvider())
            .markdownInlineImageProvider(ChatInlineImageProvider())
            .environment(\.openURL, OpenURLAction { ChatLinks.open($0) })
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Settled markdown, parsed through `MarkdownCache` under its row key.
struct ChatMarkdownText: View {
    let key: String
    let source: String

    var body: some View {
        MarkdownSurface(document: MarkdownCache.shared.content(forKey: key, source: source))
    }
}

/// Streaming markdown, parsed at most ten times a second.
struct ChatStreamingMarkdown: View {
    let key: String
    let source: String
    @State private var document = ChatDocument()

    var body: some View {
        MarkdownSurface(document: document)
            .task(id: source) {
                document = await MarkdownCache.shared.partial(forKey: key, source: source)
            }
    }
}
