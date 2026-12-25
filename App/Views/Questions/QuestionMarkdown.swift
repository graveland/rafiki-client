import MarkdownUI
import SwiftUI

/// Markdown for the question surfaces. Images draw their address and a symbol
/// rather than being fetched, and only http and https links open.
struct QuestionMarkdown: View {
    private let source: String
    private let foreground: Color?

    init(_ source: String, foreground: Color? = nil) {
        self.source = source
        self.foreground = foreground
    }

    var body: some View {
        styled
            .markdownImageProvider(QuestionImageProvider())
            .markdownInlineImageProvider(QuestionInlineImageProvider())
            .environment(
                \.openURL,
                OpenURLAction { url in
                    guard let scheme = url.scheme?.lowercased(),
                        scheme == "http" || scheme == "https"
                    else { return .handled }
                    return .systemAction
                }
            )
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var styled: some View {
        if let foreground {
            Markdown(MarkdownContent(source))
                .markdownTextStyle(\.text) { ForegroundColor(foreground) }
                .markdownTextStyle(\.link) { ForegroundColor(foreground) }
        } else {
            Markdown(MarkdownContent(source))
        }
    }
}

/// Draws an image's address instead of loading it.
private struct QuestionImageProvider: ImageProvider {
    func makeImage(url: URL?) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "photo")
            Text(url?.absoluteString ?? "Image")
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// Draws a symbol in place of an inline image; nothing is fetched.
private struct QuestionInlineImageProvider: InlineImageProvider {
    func image(with url: URL, label: String) async throws -> Image {
        Image(systemName: "photo")
    }
}
