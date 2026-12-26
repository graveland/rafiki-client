import RafikiKit
import SwiftUI

/// What an agent says: a muted green, apart from the operator's blue and the grey tool calls.
let agentBubbleBackground = Color("AgentBubble")

extension ToolKind {
    var tint: Color {
        switch self {
        case .shell: .orange
        case .read: .blue
        case .edit: .yellow
        case .search: .teal
        case .web: .indigo
        case .agent: .pink
        case .memory: .purple
        case .task: .mint
        case .question: .orange
        case .other: .secondary
        }
    }
}

/// Which edge of a transcript a bubble hugs.
enum ChatBubbleSide {
    case leading
    case trailing
}

/// The look every transcript bubble shares: the rounded fill, the edge it hugs,
/// and the 60pt gutter that keeps it from spanning the full width. The content
/// is the bubble's body; an accessory is drawn outside the fill, on the same
/// side as the gutter.
///
/// The horizontal padding is the caller's.
struct ChatBubbleChrome<Content: View, Accessory: View>: View {
    let side: ChatBubbleSide
    let background: Color
    /// The text colour inside the fill. nil leaves the ambient style alone.
    let foreground: Color?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .center) {
            if side == .trailing {
                Spacer(minLength: 60)
                accessory
            }
            content
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(background)
                .foregroundStyleIf(foreground)
                .clipShape(RoundedRectangle(cornerRadius: 16))
            if side == .leading {
                accessory
                Spacer(minLength: 60)
            }
        }
    }
}

extension ChatBubbleChrome where Accessory == EmptyView {
    init(
        side: ChatBubbleSide,
        background: Color,
        foreground: Color? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            side: side,
            background: background,
            foreground: foreground,
            accessory: { EmptyView() },
            content: content
        )
    }
}

extension View {
    /// Apply a foreground colour only when one is given, so a bubble with no
    /// explicit colour inherits the ambient style unchanged.
    @ViewBuilder
    fileprivate func foregroundStyleIf(_ color: Color?) -> some View {
        if let color {
            foregroundStyle(color)
        } else {
            self
        }
    }
}

extension View {
    /// The fill behind tool calls, events and thinking: tighter than a message bubble, and the
    /// full width, so the messages stand out.
    func transcriptCard() -> some View {
        padding(.horizontal, 10)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}
