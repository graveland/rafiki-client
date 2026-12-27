import Foundation
import Observation
import RafikiSDK

/// Which models the picker lists, and in what order.
///
/// The catalog has no answer for many models, local ones above all. A missing value is
/// never read as "no": a filter keeps the model, and a sort puts it last in both
/// directions. The TUI and `rafiki models` follow the same rules (`pkg/modelquery`).
public struct ModelQuery: Codable, Equatable, Sendable {
    public enum Sort: String, Codable, CaseIterable, Sendable {
        case recommended, name, newest, cheapest, context, intelligence, coding

        public var title: String {
            switch self {
            case .recommended: "Best for agents"
            case .name: "Name"
            case .newest: "Newest"
            case .cheapest: "Cheapest"
            case .context: "Largest context"
            case .intelligence: "Intelligence score"
            case .coding: "Coding score"
            }
        }
    }

    public var text = ""
    public var provider: String?
    /// Leaves out models known not to call tools, which cannot work as agents.
    public var tools = true
    public var vision = false
    public var reasoning = false
    /// The highest input price, in USD per million tokens.
    public var maxPrice: Double?
    public var minContext: Int32?
    public var sort = Sort.recommended

    public init() {}

    /// The search text is not saved: a picker that opens on an old search looks empty.
    private enum CodingKeys: String, CodingKey {
        case provider, tools, vision, reasoning, maxPrice, minContext, sort
    }

    private static let defaultsKey = "modelQuery"

    /// The filters and the order as they were last left.
    static func saved(in defaults: UserDefaults) -> ModelQuery {
        defaults.data(forKey: defaultsKey)
            .flatMap { try? JSONDecoder().decode(ModelQuery.self, from: $0) } ?? ModelQuery()
    }

    func save(in defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    /// Whether anything but the search text differs from a new query.
    public var hasFilters: Bool {
        var plain = ModelQuery()
        plain.text = text
        plain.sort = sort
        return self != plain
    }

    /// Drops every filter and the search text, and keeps the order.
    public mutating func clear() {
        let sort = sort
        self = ModelQuery()
        self.sort = sort
    }

    public func apply(to rows: [Rafiki_V1_ModelRow]) -> [Rafiki_V1_ModelRow] {
        let words = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let matching = rows.filter { admits($0) && Self.matches($0, words: words) }
        let sorted = matching.sorted(by: isBefore)
        guard let word = words.first, words.count == 1 else { return sorted }
        let exact = sorted.filter { $0.id.lowercased() == word || $0.model.lowercased() == word }
        guard !exact.isEmpty else { return sorted }
        let ids = Set(exact.map(\.id))
        return exact + sorted.filter { !ids.contains($0.id) }
    }

    /// Every word must appear in the id or the name. Punctuation does not count, so
    /// "opus5.6" finds `claude-opus-5-6`.
    private static func matches(_ row: Rafiki_V1_ModelRow, words: [String]) -> Bool {
        guard !words.isEmpty else { return true }
        let plain = "\(row.id) \(row.name)".lowercased()
        let squashed = [squash(row.id), squash(row.name)]
        return words.allSatisfy { word in
            if plain.contains(word) { return true }
            let bare = squash(word)
            return !bare.isEmpty && squashed.contains { $0.contains(bare) }
        }
    }

    private static func squash(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private func admits(_ row: Rafiki_V1_ModelRow) -> Bool {
        if let provider, row.provider != provider { return false }
        if tools, ModelFacts.tools(row) == false { return false }
        if vision, ModelFacts.vision(row) == false { return false }
        if reasoning, ModelFacts.reasoning(row) == false { return false }
        if let maxPrice, row.hasPromptUsd, row.promptUsd * 1e6 > maxPrice + 1e-9 { return false }
        if let minContext, row.hasContextWindow, row.contextWindow < minContext { return false }
        return true
    }

    private func isBefore(_ a: Rafiki_V1_ModelRow, _ b: Rafiki_V1_ModelRow) -> Bool {
        let descending = sort != .cheapest
        for key in Self.keys(sort) {
            switch (key(a), key(b)) {
            case (nil, nil): continue
            case (nil, _): return false
            case (_, nil): return true
            case (let left?, let right?):
                if left != right { return descending ? left > right : left < right }
            }
        }
        if sort == .name {
            let order = ModelFacts.title(a).localizedStandardCompare(ModelFacts.title(b))
            if order != .orderedSame { return order == .orderedAscending }
        }
        return a.id < b.id
    }

    private static func keys(_ sort: Sort) -> [(Rafiki_V1_ModelRow) -> Double?] {
        switch sort {
        case .recommended:
            [
                { $0.hasAgenticIndex ? $0.agenticIndex : nil },
                { $0.hasIntelligenceIndex ? $0.intelligenceIndex : nil },
            ]
        case .name: []
        case .newest:
            [{ $0.hasCreated && $0.created.seconds > 0 ? Double($0.created.seconds) : nil }]
        case .cheapest:
            [
                { $0.hasPromptUsd ? $0.promptUsd : nil },
                { $0.hasCompletionUsd ? $0.completionUsd : nil },
            ]
        case .context: [{ $0.hasContextWindow ? Double($0.contextWindow) : nil }]
        case .intelligence: [{ $0.hasIntelligenceIndex ? $0.intelligenceIndex : nil }]
        case .coding: [{ $0.hasCodingIndex ? $0.codingIndex : nil }]
        }
    }
}

/// A form with a model that the picker chooses.
@MainActor
public protocol ModelChoosing: AnyObject, Observable {
    var model: String { get set }
    var modelQuery: ModelQuery { get set }
    var models: [Rafiki_V1_ModelRow] { get }
    var recentModels: [Rafiki_V1_ModelRow] { get }
    /// What an empty model means, or nil when one must be chosen.
    var emptyModelTitle: String? { get }
    var loadError: String? { get }
}

/// What the catalog says about one model. Nil is "the catalog does not say".
public enum ModelFacts {
    public static func title(_ row: Rafiki_V1_ModelRow) -> String {
        row.name.isEmpty ? row.id : row.name
    }

    public static func tools(_ row: Rafiki_V1_ModelRow) -> Bool? { accepts("tools", row) }

    public static func reasoning(_ row: Rafiki_V1_ModelRow) -> Bool? { accepts("reasoning", row) }

    public static func vision(_ row: Rafiki_V1_ModelRow) -> Bool? {
        row.inputModalities.isEmpty ? nil : row.inputModalities.contains("image")
    }

    private static func accepts(_ parameter: String, _ row: Rafiki_V1_ModelRow) -> Bool? {
        row.supportedParameters.isEmpty ? nil : row.supportedParameters.contains(parameter)
    }

    /// The providers in `rows`, in name order.
    public static func providers(_ rows: [Rafiki_V1_ModelRow]) -> [String] {
        Set(rows.map(\.provider)).filter { !$0.isEmpty }.sorted()
    }

    /// Context size and price in one line, holding only what the catalog reports.
    public static func summary(_ row: Rafiki_V1_ModelRow) -> String {
        var parts: [String] = []
        if row.hasContextWindow, row.contextWindow > 0 {
            parts.append("\(tokens(row.contextWindow)) context")
        }
        if row.hasPromptUsd, row.hasCompletionUsd {
            if row.promptUsd == 0, row.completionUsd == 0 {
                parts.append("free")
            } else {
                parts.append("\(price(row.promptUsd)) in, \(price(row.completionUsd)) out per M")
            }
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    public static func tokens(_ count: Int32) -> String {
        if count >= 1_000_000 {
            return "\(trimmed(Double(count) / 1_000_000, digits: 1))M"
        }
        return count >= 1000 ? "\(count / 1000)K" : "\(count)"
    }

    private static func price(_ perToken: Double) -> String {
        "$\(trimmed(perToken * 1e6, digits: 2))"
    }

    private static func trimmed(_ value: Double, digits: Int) -> String {
        var text = String(format: "%.\(digits)f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}
