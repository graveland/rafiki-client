import RafikiKit
import SwiftUI

#if os(macOS)
    import AppKit
    typealias PlatformFont = NSFont
    typealias PlatformColor = NSColor
#else
    import UIKit
    typealias PlatformFont = UIFont
    typealias PlatformColor = UIColor
#endif

extension NSAttributedString.Key {
    /// The box behind a code block, a number of its own for each block.
    static let chatBox = NSAttributedString.Key("rafiki.chatBox")
    /// The number of bars left of a quote.
    static let chatQuote = NSAttributedString.Key("rafiki.chatQuote")
    /// A line across the text.
    static let chatRule = NSAttributedString.Key("rafiki.chatRule")
}

/// Measures of a drawn message, in points or in units of the body text's size.
enum ChatTextMetrics {
    static let boxPadding: CGFloat = 8
    static let boxRadius: CGFloat = 6
    static let quoteIndent: CGFloat = 12
    static let quoteBar: CGFloat = 3

    /// How far a list moves its text in, for the characters of its longest marker.
    static func listIndent(_ characters: Int) -> CGFloat {
        max(1.6, 0.62 * CGFloat(characters) + 0.6)
    }
}

/// Draws the blocks of a message as one attributed text.
struct ChatTextStyle {
    let body: PlatformFont
    /// nil for the ordinary text colour.
    var color: PlatformColor?

    init(body: PlatformFont = .preferredFont(forTextStyle: .body), color: PlatformColor? = nil) {
        self.body = body
        self.color = color
    }

    #if os(macOS)
        private static let primary = NSColor.labelColor
        private static let secondary = NSColor.secondaryLabelColor
        private static let link = NSColor.controlAccentColor
    #else
        private static let primary = UIColor.label
        private static let secondary = UIColor.secondaryLabel
        private static let link = UIColor.tintColor
    #endif

    func string(_ blocks: [ChatDocument.Block]) -> NSAttributedString {
        let string = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            let next = blocks.indices.contains(index + 1) ? blocks[index + 1] : nil
            string.append(draw(block, number: index, next: next))
        }
        return string
    }

    private func draw(
        _ block: ChatDocument.Block, number: Int, next: ChatDocument.Block?
    ) -> NSAttributedString {
        let string = NSMutableAttributedString()
        let paragraph = paragraphStyle(block)
        if let marker = block.marker {
            string.append(draw(marker, depth: block.lists.count))
        }
        for span in block.spans {
            string.append(NSAttributedString(string: span.text, attributes: attributes(span, in: block)))
        }
        if block.kind == .rule {
            string.addAttributes(
                [.chatRule: true, .chatCopy: "---"], range: NSRange(location: 0, length: string.length))
        }
        if let next {
            var end: [NSAttributedString.Key: Any] = [
                .font: string.length > 0
                    ? string.attribute(.font, at: string.length - 1, effectiveRange: nil) ?? body : body
            ]
            if next.isApart { end[.chatCopy] = ChatCopy.blockEnd }
            string.append(NSAttributedString(string: "\n", attributes: end))
        }
        let all = NSRange(location: 0, length: string.length)
        string.addAttribute(.paragraphStyle, value: paragraph, range: all)
        if block.quotes > 0 { string.addAttribute(.chatQuote, value: block.quotes, range: all) }
        if block.kind == .code { string.addAttribute(.chatBox, value: number, range: all) }
        spaceLines(of: string, block: block, next: next, style: paragraph)
        return string
    }

    private func draw(_ marker: String, depth: Int) -> NSAttributedString {
        let size = body.pointSize
        // The bullets of the text font are hard to see, and the boxes make their line higher.
        let (glyph, scale, raise): (String, CGFloat, CGFloat) =
            switch marker {
            case "•": ("●", 0.4, 0.2)
            case "◦": ("○", 0.4, 0.2)
            case "▪": ("■", 0.4, 0.2)
            case "☑", "☐": (marker, 0.8, 0)
            default: (marker, 1, 0)
            }
        return NSAttributedString(
            string: "\t\(glyph)\t",
            attributes: [
                .font: PlatformFont.monospacedDigitSystemFont(ofSize: size * scale, weight: .regular),
                .foregroundColor: color ?? Self.primary,
                .baselineOffset: size * raise,
                .chatCopy: ChatCopy.marker(marker, depth: depth),
            ])
    }

    /// The space around a block goes on its first and last line: a newline in code or in a
    /// paragraph also starts a paragraph for the layout.
    private func spaceLines(
        of string: NSMutableAttributedString, block: ChatDocument.Block, next: ChatDocument.Block?,
        style: NSParagraphStyle
    ) {
        let text = string.string as NSString
        guard text.length > 0 else { return }
        let padding = block.kind == .code ? ChatTextMetrics.boxPadding : 0
        let above = CGFloat(block.gap) * body.pointSize
        let first = text.paragraphRange(for: NSRange(location: 0, length: 0))
        let last = text.paragraphRange(for: NSRange(location: text.length - 1, length: 0))
        func change(_ range: NSRange, _ change: (NSMutableParagraphStyle) -> Void) {
            let own =
                (string.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                as? NSParagraphStyle ?? style).mutableCopy() as! NSMutableParagraphStyle
            change(own)
            string.addAttribute(.paragraphStyle, value: own, range: range)
        }
        if above + padding > 0, block.gap > 0 {
            change(first) { $0.paragraphSpacingBefore = above + padding }
        }
        if padding > 0, next != nil {
            change(last) { $0.paragraphSpacing = padding }
        }
        if block.marker != nil, block.kind != .code {
            // Lines after the first of an item have no marker to indent them.
            let rest = NSRange(location: NSMaxRange(first), length: text.length - NSMaxRange(first))
            if rest.length > 0 {
                string.enumerateAttribute(.paragraphStyle, in: rest) { value, range, _ in
                    guard let value = value as? NSParagraphStyle else { return }
                    let own = value.mutableCopy() as! NSMutableParagraphStyle
                    own.firstLineHeadIndent = own.headIndent
                    string.addAttribute(.paragraphStyle, value: own, range: range)
                }
            }
        }
    }

    private func paragraphStyle(_ block: ChatDocument.Block) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let quote = CGFloat(block.quotes) * ChatTextMetrics.quoteIndent
        let lists = block.lists.map { ChatTextMetrics.listIndent($0) * body.pointSize }
        let indent = quote + lists.reduce(0, +)
        let padding = block.kind == .code ? ChatTextMetrics.boxPadding : 0
        style.headIndent = indent + padding
        style.tailIndent = -padding
        if block.marker != nil {
            style.firstLineHeadIndent = indent - (lists.last ?? 0)
            style.tabStops = [
                NSTextTab(textAlignment: .right, location: indent - 0.4 * body.pointSize),
                NSTextTab(textAlignment: .left, location: indent + padding),
            ]
        } else {
            style.firstLineHeadIndent = style.headIndent
        }
        if block.kind == .code {
            let space = (" " as NSString).size(withAttributes: [.font: mono(0.92)]).width
            style.defaultTabInterval = 4 * space
            if block.marker == nil { style.tabStops = [] }
        }
        if block.kind == .paragraph { style.lineSpacing = 0.15 * body.pointSize }
        return style
    }

    private func attributes(
        _ span: ChatDocument.Span, in block: ChatDocument.Block
    ) -> [NSAttributedString.Key: Any] {
        var scale: CGFloat = 1
        var weight = PlatformFont.Weight.regular
        var textColor = color ?? Self.primary
        switch block.kind {
        case .heading(let level):
            scale = [1.3, 1.15, 1.05][safe: level - 1] ?? 1
            weight = .semibold
            if level == 6 { textColor = Self.secondary }
        case .code: scale = 0.92
        case .rule: scale = 0.6
        case .paragraph: break
        }
        if span.style.contains(.bold) { weight = .semibold }
        var font: PlatformFont
        if span.style.contains(.code) {
            font = mono(block.kind == .code ? scale : scale * 0.94, weight)
        } else if weight == .regular, scale == 1 {
            font = body
        } else {
            font = .systemFont(ofSize: body.pointSize * scale, weight: weight)
        }
        if span.style.contains(.italic) { font = font.italicized }
        if span.style.contains(.image) { textColor = Self.secondary }
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor]
        if span.style.contains(.struck) {
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        if let link = span.link {
            attributes[.link] = link
            attributes[.foregroundColor] = color ?? Self.link
            if color != nil { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        }
        return attributes
    }

    private func mono(_ scale: CGFloat, _ weight: PlatformFont.Weight = .regular) -> PlatformFont {
        .monospacedSystemFont(ofSize: body.pointSize * scale, weight: weight)
    }
}

extension PlatformFont {
    fileprivate var italicized: PlatformFont {
        #if os(macOS)
            NSFont(
                descriptor: fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(.italic)),
                size: pointSize) ?? self
        #else
            fontDescriptor.withSymbolicTraits(fontDescriptor.symbolicTraits.union(.traitItalic))
                .map { UIFont(descriptor: $0, size: pointSize) } ?? self
        #endif
    }
}

extension Array {
    fileprivate subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
