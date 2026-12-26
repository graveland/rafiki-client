@preconcurrency import MarkdownUI
import SwiftUI

extension Theme {
    /// Markdown appearance for every markdown surface in the app: tight
    /// paragraph margins and headings scaled to fit inside a transcript.
    @MainActor static let chat = Theme()
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.94))
        }
        .heading1 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.8), bottom: .em(0.4))
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.3))
                }
        }
        .heading2 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.8), bottom: .em(0.4))
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.15))
                }
        }
        .heading3 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.7), bottom: .em(0.3))
                .markdownTextStyle {
                    FontWeight(.semibold)
                    FontSize(.em(1.05))
                }
        }
        .heading4 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.7), bottom: .em(0.3))
                .markdownTextStyle { FontWeight(.semibold) }
        }
        .heading5 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.7), bottom: .em(0.3))
                .markdownTextStyle { FontWeight(.semibold) }
        }
        .heading6 { configuration in
            configuration.label
                .markdownMargin(top: .em(0.7), bottom: .em(0.3))
                .markdownTextStyle {
                    FontWeight(.semibold)
                    ForegroundColor(.secondary)
                }
        }
        .paragraph { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .relativeLineSpacing(.em(0.15))
                .markdownMargin(top: .zero, bottom: .em(0.5))
        }
        .blockquote { configuration in
            configuration.label
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.4))
                        .frame(width: 3)
                }
                .markdownMargin(top: .zero, bottom: .em(0.5))
        }
        .codeBlock { configuration in
            configuration.label
                .fixedSize(horizontal: false, vertical: true)
                .markdownTextStyle {
                    FontFamilyVariant(.monospaced)
                    FontSize(.em(0.92))
                }
                .padding(8)
                .background(Color.primary.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .markdownMargin(top: .zero, bottom: .em(0.5))
        }
        .listItem { configuration in
            configuration.label
                .markdownMargin(top: .em(0.15))
        }
        .table { configuration in
            ChatTableBlock(configuration: configuration)
        }
        .tableCell { configuration in
            configuration.label
                .markdownTextStyle {
                    if configuration.row == 0 {
                        FontWeight(.semibold)
                    }
                    BackgroundColor(nil)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 6)
                .padding(.horizontal, 10)
                .relativeLineSpacing(.em(0.2))
        }
        .image { configuration in
            VStack(alignment: .leading, spacing: 4) {
                let alt = configuration.content.renderPlainText()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !alt.isEmpty {
                    Text(alt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                configuration.label
            }
        }
}

/// Table rows with horizontal separators only, no outer box and no vertical
/// rules. On iOS the table scrolls horizontally, because a wide table cannot
/// compress into a phone's width.
private struct ChatTableBlock: View {
    let configuration: BlockConfiguration

    private var styledTable: some View {
        configuration.label
            .markdownTableBorderStyle(
                TableBorderStyle(
                    .insideHorizontalBorders,
                    color: Color.secondary.opacity(0.3),
                    width: 1
                )
            )
            .markdownTableBackgroundStyle(.clear)
    }

    var body: some View {
        #if os(iOS)
            ScrollView(.horizontal, showsIndicators: false) {
                styledTable.fixedSize()
            }
            .markdownMargin(top: .zero, bottom: .em(0.5))
        #else
            styledTable
                .fixedSize(horizontal: false, vertical: true)
                .markdownMargin(top: .zero, bottom: .em(0.5))
        #endif
    }
}

var bubbleBackground: Color {
    #if os(iOS)
        Color(.secondarySystemBackground)
    #else
        Color.primary.opacity(0.08)
    #endif
}
