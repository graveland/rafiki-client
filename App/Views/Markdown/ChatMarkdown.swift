@preconcurrency import MarkdownUI
import SwiftUI

extension Theme {
    /// The look of a table in a message. A cell holds only a line of text.
    @MainActor static let chat = Theme()
        .code {
            FontFamilyVariant(.monospaced)
            FontSize(.em(0.94))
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
