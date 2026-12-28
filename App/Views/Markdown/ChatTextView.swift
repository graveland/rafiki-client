import RafikiKit
import SwiftUI

#if os(macOS)
    import AppKit

    /// Text of a message, of which any part can be selected.
    private struct ChatTextRepresentable: NSViewRepresentable {
        let text: NSAttributedString

        func makeNSView(context: Context) -> ChatNSTextView { ChatNSTextView(content: ChatTextLayout()) }

        func updateNSView(_ view: ChatNSTextView, context: Context) { view.set(text) }

        func sizeThatFits(
            _ proposal: ProposedViewSize, nsView: ChatNSTextView, context: Context
        ) -> CGSize? {
            nsView.content.size(for: proposal.width)
        }
    }

    final class ChatNSTextView: NSTextView {
        fileprivate let content: ChatTextLayout

        fileprivate init(content: ChatTextLayout) {
            self.content = content
            super.init(frame: .zero, textContainer: content.container)
            isEditable = false
            isSelectable = true
            drawsBackground = false
            isVerticallyResizable = false
            isHorizontallyResizable = false
            content.container.widthTracksTextView = false
            textContainerInset = .zero
            linkTextAttributes = [.cursor: NSCursor.pointingHand]
            setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not in a nib") }

        fileprivate func set(_ text: NSAttributedString) {
            guard content.set(text) else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }

        override var textContainerOrigin: NSPoint { NSPoint(x: 0, y: content.insets.top) }

        // Not when the frame is set: a text view sets its own while its text is measured.
        override func viewWillDraw() {
            content.show(in: bounds.width)
            super.viewWillDraw()
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            content.show(in: bounds.width)
            return super.hitTest(point)
        }

        override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

        override func writeSelection(
            to board: NSPasteboard, type: NSPasteboard.PasteboardType
        ) -> Bool {
            guard type == .string, let textStorage else { return false }
            let parts = selectedRanges.map { ChatCopy.text(textStorage, in: $0.rangeValue) }
            return board.setString(parts.joined(separator: "\n"), forType: .string)
        }

        override func clicked(onLink link: Any, at charIndex: Int) {
            if let url = link as? URL { _ = ChatLinks.open(url) }
        }

        /// One selection at a time in the whole conversation.
        override func resignFirstResponder() -> Bool {
            let resigned = super.resignFirstResponder()
            if resigned { setSelectedRange(NSRange(location: 0, length: 0)) }
            return resigned
        }

        /// Keys that do not change the selection scroll the conversation.
        override func keyDown(with event: NSEvent) {
            if event.modifierFlags.contains(.shift) {
                super.keyDown(with: event)
            } else {
                nextResponder?.keyDown(with: event)
            }
        }
    }
#else
    import UIKit

    /// Text of a message, of which any part can be selected.
    private struct ChatTextRepresentable: UIViewRepresentable {
        let text: NSAttributedString

        func makeUIView(context: Context) -> ChatUITextView { ChatUITextView(content: ChatTextLayout()) }

        func updateUIView(_ view: ChatUITextView, context: Context) { view.set(text) }

        func sizeThatFits(
            _ proposal: ProposedViewSize, uiView: ChatUITextView, context: Context
        ) -> CGSize? {
            uiView.content.size(for: proposal.width)
        }
    }

    final class ChatUITextView: UITextView, UITextViewDelegate {
        fileprivate let content: ChatTextLayout

        fileprivate init(content: ChatTextLayout) {
            self.content = content
            super.init(frame: .zero, textContainer: content.container)
            isEditable = false
            isSelectable = true
            isScrollEnabled = false
            backgroundColor = .clear
            content.container.widthTracksTextView = false
            content.container.heightTracksTextView = false
            textContainerInset = .zero
            linkTextAttributes = [:]
            textDragInteraction?.isEnabled = false
            delegate = self
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not in a nib") }

        fileprivate func set(_ text: NSAttributedString) {
            guard content.set(text) else { return }
            let inset = UIEdgeInsets(
                top: content.insets.top, left: 0, bottom: content.insets.bottom, right: 0)
            if textContainerInset != inset { textContainerInset = inset }
            invalidateIntrinsicContentSize()
            setNeedsLayout()
            setNeedsDisplay()
        }

        override func layoutSubviews() {
            content.show(in: bounds.width)
            super.layoutSubviews()
        }

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            content.show(in: bounds.width)
            return super.hitTest(point, with: event)
        }

        override func copy(_ sender: Any?) {
            UIPasteboard.general.string = ChatCopy.text(textStorage, in: selectedRange)
        }

        func textView(
            _ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction
        ) -> UIAction? {
            guard case .link(let url) = textItem.content else { return defaultAction }
            return UIAction { _ in _ = ChatLinks.open(url) }
        }
    }
#endif

/// The blocks of a message between two tables.
struct ChatBlocksText: View {
    let blocks: [ChatDocument.Block]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // The fonts are those of the text size that is set now.
        let _ = typeSize
        ChatTextRepresentable(text: ChatTextStyle().string(blocks))
    }
}

/// Text that is shown as it was written.
struct ChatPlainText: View {
    enum Look {
        case message
        /// Text in the accent-coloured bubble.
        case ownMessage
        case tool
        case thinking
    }

    let text: String
    let look: Look
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let _ = typeSize
        ChatTextRepresentable(
            text: NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        )
        #if os(iOS)
            // The handles of a selection are drawn in the tint.
            .tint(look == .ownMessage ? .white : nil)
        #endif
    }

    private var font: PlatformFont {
        switch look {
        case .message, .ownMessage: .preferredFont(forTextStyle: .body)
        case .tool, .thinking:
            .monospacedSystemFont(
                ofSize: PlatformFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
        }
    }

    private var color: PlatformColor {
        switch look {
        case .ownMessage: .white
        #if os(macOS)
            case .message, .tool: .labelColor
            case .thinking: .secondaryLabelColor
        #else
            case .message, .tool: .label
            case .thinking: .secondaryLabel
        #endif
        }
    }
}
