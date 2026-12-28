import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// A markdown message as the few long texts it is drawn as.
///
/// A selection cannot leave the view it starts in. So everything between two tables is one text,
/// whose blocks say how far they are indented and how far apart they stand, and only a table is
/// drawn by itself.
public struct ChatDocument: Equatable, Sendable {
    public enum Piece: Equatable, Sendable {
        case text([Block])
        /// The markdown of one table.
        case table(String)
    }

    public struct Block: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case paragraph
            case heading(Int)
            case code
            case rule
        }

        public var kind: Kind
        public var spans: [Span]
        /// The lists around the block, outermost first, each as the number of characters of its
        /// longest marker.
        public var lists: [Int]
        /// How many quotes are around the block.
        public var quotes: Int
        /// The bullet or number, on the first block of a list item.
        public var marker: String?
        /// The space above, in units of the body text's size. 0 for the first block.
        public var gap: Double
        /// Whether a copied text has an empty line above the block.
        public var isApart: Bool

        public init(
            kind: Kind, spans: [Span], lists: [Int] = [], quotes: Int = 0, marker: String? = nil,
            gap: Double = 0, isApart: Bool = false
        ) {
            self.kind = kind
            self.spans = spans
            self.lists = lists
            self.quotes = quotes
            self.marker = marker
            self.gap = gap
            self.isApart = isApart
        }

        public var text: String { spans.map(\.text).joined() }
    }

    public struct Span: Equatable, Sendable {
        public var text: String
        public var style: Style
        /// Set only for a link that may be opened.
        public var link: URL?

        public init(_ text: String, _ style: Style = [], link: URL? = nil) {
            self.text = text
            self.style = style
            self.link = link
        }
    }

    public struct Style: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let bold = Style(rawValue: 1)
        public static let italic = Style(rawValue: 2)
        public static let code = Style(rawValue: 4)
        public static let struck = Style(rawValue: 8)
        /// Stands for an image, which is never fetched.
        public static let image = Style(rawValue: 16)
    }

    public private(set) var pieces: [Piece] = []

    public init() {}

    /// Parses what an agent wrote, with its single newlines kept.
    public init(markdown raw: String) {
        let source = MarkdownRules.hardBreaks(raw)
        var reader = Reader(lines: source.components(separatedBy: "\n"))
        MarkdownParser.withDocument(source) { reader.read(blocksOf: $0, in: .init()) }
        reader.endText()
        pieces = reader.pieces
    }
}

private typealias Node = UnsafeMutablePointer<cmark_node>

private enum MarkdownParser {
    static func withDocument(_ source: String, _ body: (Node) -> Void) {
        cmark_gfm_core_extensions_ensure_registered()
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else { return }
        defer { cmark_parser_free(parser) }
        for name in ["autolink", "strikethrough", "tagfilter", "tasklist", "table"] {
            guard let syntax = cmark_find_syntax_extension(name) else { continue }
            cmark_parser_attach_syntax_extension(parser, syntax)
        }
        cmark_parser_feed(parser, source, source.utf8.count)
        guard let document = cmark_parser_finish(parser) else { return }
        defer { cmark_node_free(document) }
        body(document)
    }
}

extension Node {
    fileprivate var type: String { String(cString: cmark_node_get_type_string(self)) }

    fileprivate var literal: String { cmark_node_get_literal(self).map { String(cString: $0) } ?? "" }

    fileprivate var url: String { cmark_node_get_url(self).map { String(cString: $0) } ?? "" }

    fileprivate var children: [Node] {
        var nodes: [Node] = []
        var next = cmark_node_first_child(self)
        while let node = next {
            nodes.append(node)
            next = cmark_node_next(node)
        }
        return nodes
    }
}

private struct Reader {
    /// What is around the blocks being read.
    struct Place {
        var lists: [Int] = []
        var quotes = 0
        /// Whether the innermost list has no empty lines between its items.
        var isTight = false
    }

    let lines: [String]
    var pieces: [ChatDocument.Piece] = []
    private var text: [ChatDocument.Block] = []
    /// The marker of the list item whose first block comes next.
    private var marker: String?
    private var spaceBelow = 0.0

    init(lines: [String]) {
        self.lines = lines
    }

    mutating func endText() {
        if !text.isEmpty { pieces.append(.text(text)) }
        text = []
        spaceBelow = 0
    }

    mutating func read(blocksOf parent: Node, in place: Place) {
        for node in parent.children { read(node, in: place) }
    }

    private mutating func read(_ node: Node, in place: Place) {
        switch node.type {
        case "paragraph":
            add(.paragraph, spans(of: node), in: place, above: 0, below: place.isTight ? 0 : 0.5)
        case "heading":
            let level = Int(cmark_node_get_heading_level(node))
            add(
                .heading(level), spans(of: node), in: place, above: level < 3 ? 0.8 : 0.7,
                below: level < 3 ? 0.4 : 0.3)
        case "code_block":
            let code = node.literal
            add(
                .code, [.init(code.hasSuffix("\n") ? String(code.dropLast()) : code, .code)],
                in: place, above: 0.5, below: 0.5)
        case "html_block":
            let html = node.literal.trimmingCharacters(in: .newlines)
            add(.paragraph, [.init(html)], in: place, above: 0, below: 0.5)
        case "thematic_break":
            add(.rule, [.init(" ")], in: place, above: 0.5, below: 0.5)
        case "block_quote":
            var inside = place
            inside.quotes += 1
            inside.isTight = false
            read(blocksOf: node, in: inside)
            spaceBelow = max(spaceBelow, 0.5)
        case "list":
            read(list: node, in: place)
        case "table":
            addMarkerAlone(in: place)
            endText()
            let first = Int(cmark_node_get_start_line(node)) - 1
            let last = min(Int(cmark_node_get_end_line(node)), lines.count)
            guard first >= 0, first < last else { return }
            // Inside a list or a quote each line starts with what that is written with.
            let margin = CharacterSet(charactersIn: " \t>")
            let rows = lines[first..<last].map { $0.trimmingCharacters(in: margin) }
            pieces.append(.table(rows.joined(separator: "\n")))
        default:
            read(blocksOf: node, in: place)
        }
    }

    private mutating func read(list: Node, in place: Place) {
        let items = list.children
        let isOrdered = cmark_node_get_list_type(list) == CMARK_ORDERED_LIST
        let start = Int(cmark_node_get_list_start(list))
        let bullet = ["•", "◦", "▪"][min(place.lists.count, 2)]
        let markers = items.enumerated().map { index, item in
            if item.type == "tasklist" {
                return cmark_gfm_extensions_get_tasklist_item_checked(item) ? "☑" : "☐"
            }
            return isOrdered ? "\(start + index)." : bullet
        }
        var inside = place
        inside.lists.append(markers.map(\.count).max() ?? 1)
        inside.isTight = cmark_node_get_list_tight(list) != 0
        for (item, own) in zip(items, markers) {
            // An item that starts with a list: its own marker has a line to itself.
            addMarkerAlone(in: place)
            marker = own
            read(blocksOf: item, in: inside)
            addMarkerAlone(in: inside)
        }
        if place.lists.isEmpty { spaceBelow = max(spaceBelow, 0.5) }
    }

    /// Adds the marker of an item that has no text of its own to stand before.
    private mutating func addMarkerAlone(in place: Place) {
        guard marker != nil else { return }
        add(.paragraph, [], in: place, above: 0, below: 0)
    }

    private mutating func add(
        _ kind: ChatDocument.Block.Kind, _ spans: [ChatDocument.Span], in place: Place,
        above: Double, below: Double
    ) {
        let startsItem = marker != nil
        let gap = text.isEmpty ? 0 : max(spaceBelow, above, startsItem ? 0.15 : 0)
        text.append(
            .init(
                kind: kind, spans: spans, lists: place.lists, quotes: place.quotes, marker: marker,
                gap: gap, isApart: gap >= 0.3))
        marker = nil
        spaceBelow = below
    }

    // MARK: - Inline

    private func spans(of block: Node) -> [ChatDocument.Span] {
        var spans: [ChatDocument.Span] = []
        for node in block.children { append(node, style: [], link: nil, to: &spans) }
        return spans
    }

    private func append(
        _ node: Node, style: ChatDocument.Style, link: URL?, to spans: inout [ChatDocument.Span]
    ) {
        var style = style
        var link = link
        switch node.type {
        case "text", "html_inline":
            return add(node.literal, style, link, to: &spans)
        case "code":
            return add(node.literal, style.union(.code), link, to: &spans)
        case "softbreak":
            return add(" ", style, link, to: &spans)
        case "linebreak":
            return add("\n", style, link, to: &spans)
        case "image":
            var label: [ChatDocument.Span] = []
            for child in node.children { append(child, style: [], link: nil, to: &label) }
            let alt = label.map(\.text).joined()
            let text = [alt, node.url].filter { !$0.isEmpty }.joined(separator: " ")
            return add(text.isEmpty ? "Image" : text, style.union(.image), link, to: &spans)
        case "emph": style.insert(.italic)
        case "strong": style.insert(.bold)
        case "strikethrough": style.insert(.struck)
        case "link": link = URL(string: node.url).flatMap { MarkdownRules.allowsLink($0) ? $0 : nil }
        default: break
        }
        for child in node.children { append(child, style: style, link: link, to: &spans) }
    }

    private func add(
        _ text: String, _ style: ChatDocument.Style, _ link: URL?,
        to spans: inout [ChatDocument.Span]
    ) {
        guard !text.isEmpty else { return }
        if let last = spans.last, last.style == style, last.link == link {
            spans[spans.count - 1].text += text
        } else {
            spans.append(.init(text, style, link: link))
        }
    }
}
