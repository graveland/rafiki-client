import RafikiKit
import SwiftUI

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// Draws the boxes behind code, the bars of quotes and the rules, below the selection.
final class ChatLayoutManager: NSLayoutManager {
    /// The width of the view. The container can be wider.
    var shownWidth: CGFloat = 0

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        let shown = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        if let storage = textStorage, shown.length > 0 {
            let all = NSRange(location: 0, length: storage.length)
            storage.enumerateAttribute(.chatBox, in: shown) { value, range, _ in
                guard value != nil else { return }
                var whole = NSRange()
                _ = storage.attribute(
                    .chatBox, at: range.location, longestEffectiveRange: &whole, in: all)
                drawBox(whole, at: origin)
            }
            storage.enumerateAttribute(.chatQuote, in: shown) { value, range, _ in
                guard let depth = value as? Int else { return }
                var whole = NSRange()
                _ = storage.attribute(
                    .chatQuote, at: range.location, longestEffectiveRange: &whole, in: all)
                drawBars(depth, along: whole, at: origin)
            }
            storage.enumerateAttribute(.chatRule, in: shown) { value, range, _ in
                guard value != nil else { return }
                drawRule(range, at: origin)
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    /// From the top of the first line's letters to the bottom of the last line's, without the
    /// space around the block.
    func textSpan(_ characters: NSRange) -> (top: CGFloat, bottom: CGFloat)? {
        let glyphs = glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        guard glyphs.length > 0, let storage = textStorage else { return nil }
        func line(_ glyph: Int) -> (baseline: CGFloat, font: PlatformFont) {
            let character = characterIndexForGlyph(at: glyph)
            let font = storage.attribute(.font, at: character, effectiveRange: nil) as? PlatformFont
            let baseline =
                lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + location(forGlyphAt: glyph).y
            return (baseline, font ?? .systemFont(ofSize: 12))
        }
        let first = line(glyphs.location)
        let last = line(NSMaxRange(glyphs) - 1)
        return (first.baseline - first.font.ascender, last.baseline - last.font.descender)
    }

    private func drawBox(_ characters: NSRange, at origin: CGPoint) {
        guard let span = textSpan(characters),
            let style = textStorage?.attribute(
                .paragraphStyle, at: characters.location, effectiveRange: nil) as? NSParagraphStyle
        else { return }
        let padding = ChatTextMetrics.boxPadding
        let left = style.headIndent - padding
        let rect = CGRect(
            x: origin.x + left, y: origin.y + span.top - padding,
            width: shownWidth - left, height: span.bottom - span.top + 2 * padding)
        PlatformColor.chatBox.setFill()
        path(rect, radius: ChatTextMetrics.boxRadius).fill()
    }

    private func drawBars(_ depth: Int, along characters: NSRange, at origin: CGPoint) {
        guard let span = textSpan(characters) else { return }
        PlatformColor.chatLine.setFill()
        for level in 0..<depth {
            let rect = CGRect(
                x: origin.x + CGFloat(level) * ChatTextMetrics.quoteIndent, y: origin.y + span.top,
                width: ChatTextMetrics.quoteBar, height: span.bottom - span.top)
            path(rect, radius: 0).fill()
        }
    }

    private func drawRule(_ characters: NSRange, at origin: CGPoint) {
        guard let span = textSpan(characters) else { return }
        PlatformColor.chatLine.setFill()
        let rect = CGRect(
            x: origin.x, y: origin.y + (span.top + span.bottom) / 2, width: shownWidth, height: 1)
        path(rect, radius: 0).fill()
    }

    private func path(_ rect: CGRect, radius: CGFloat) -> PlatformBezierPath {
        #if os(macOS)
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        #else
            UIBezierPath(roundedRect: rect, cornerRadius: radius)
        #endif
    }
}

#if os(macOS)
    private typealias PlatformBezierPath = NSBezierPath
#else
    private typealias PlatformBezierPath = UIBezierPath
#endif

extension PlatformColor {
    #if os(macOS)
        fileprivate static let chatBox = NSColor.labelColor.withAlphaComponent(0.06)
        fileprivate static let chatLine = NSColor.secondaryLabelColor.withAlphaComponent(0.4)
    #else
        fileprivate static let chatBox = UIColor.label.withAlphaComponent(0.06)
        fileprivate static let chatLine = UIColor.secondaryLabel.withAlphaComponent(0.4)
    #endif
}

/// The text of one view with its layout, and how large that is for each width asked about.
@MainActor
final class ChatTextLayout {
    let storage = NSTextStorage()
    let manager = ChatLayoutManager()
    let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))

    private struct Fit {
        /// The width of the container that gave this size.
        let width: CGFloat
        let size: CGSize
    }

    private static let narrowest: CGFloat = 20
    private static let unlimited: CGFloat = 100_000
    private var fits: [CGFloat: Fit] = [:]

    /// The space for the box of a code block that starts or ends the text.
    private(set) var insets = (top: CGFloat(0), bottom: CGFloat(0))

    init() {
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
    }

    /// Replaces only what follows the part both texts share, so that a text that grows keeps its
    /// layout and its selection.
    /// Returns whether anything changed.
    func set(_ text: NSAttributedString) -> Bool {
        guard !storage.isEqual(to: text) else { return false }
        let shared = sharedLength(with: text)
        storage.replaceCharacters(
            in: NSRange(location: shared, length: storage.length - shared),
            with: text.attributedSubstring(
                from: NSRange(location: shared, length: text.length - shared)))
        fits = [:]
        let padding = ChatTextMetrics.boxPadding
        func isBox(_ index: Int) -> Bool {
            storage.length > 0 && storage.attribute(.chatBox, at: index, effectiveRange: nil) != nil
        }
        insets = (isBox(0) ? padding : 0, isBox(storage.length - 1) ? padding : 0)
        return true
    }

    private func sharedLength(with text: NSAttributedString) -> Int {
        let old = storage.string as NSString
        let common = old.commonPrefix(with: text.string, options: .literal) as NSString
        var end = common.length
        // The style of a paragraph's end depends on what follows it.
        if end > 0 { end = old.paragraphRange(for: NSRange(location: end - 1, length: 0)).location }
        while end > 0 {
            let range = NSRange(location: 0, length: end)
            if storage.attributedSubstring(from: range).isEqual(to: text.attributedSubstring(from: range)) {
                return end
            }
            end = old.paragraphRange(for: NSRange(location: end - 1, length: 0)).location
        }
        return 0
    }

    /// The size of the text in `width`, no wider than its longest line.
    func size(for width: CGFloat?) -> CGSize {
        let width = min(width ?? Self.unlimited, Self.unlimited)
        // Asked how narrow the text can be. Laying it out letter by letter would take long.
        if width < Self.narrowest { return CGSize(width: max(width, 0), height: Self.narrowest) }
        if let fit = fits[width] { return fit.size }
        // A text that needs less than it is offered is laid out the same in any width between.
        if let natural = fits[Self.unlimited], natural.size.width <= width { return natural.size }
        lay(out: width)
        var right: CGFloat = 0
        let glyphs = manager.glyphRange(for: container)
        manager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, glyphs, _ in
            let character = self.manager.characterIndexForGlyph(at: glyphs.location)
            let style =
                self.storage.attribute(.paragraphStyle, at: character, effectiveRange: nil)
                as? NSParagraphStyle
            right = max(right, used.maxX - (style?.tailIndent ?? 0))
        }
        let size = CGSize(
            width: min(right.rounded(.up), width.rounded(.down)),
            height: (manager.usedRect(for: container).maxY + insets.top + insets.bottom).rounded(.up))
        fits[width] = Fit(width: width, size: size)
        return size
    }

    /// Lays the text out for a view of `width`, which `size(for:)` gave.
    func show(in width: CGFloat) {
        guard width >= Self.narrowest else { return }
        manager.shownWidth = width
        // A line can be a fraction of a point wider than the view, which is as wide as the
        // longest line rounded: the container keeps the width it was measured with.
        let measured = fits.values.filter { $0.size.width == width }.map(\.width)
        if measured.contains(container.size.width) { return manager.ensureLayout(for: container) }
        lay(out: measured.min() ?? width)
    }

    private func lay(out width: CGFloat) {
        if container.size.width != width {
            container.size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        }
        manager.ensureLayout(for: container)
    }
}
