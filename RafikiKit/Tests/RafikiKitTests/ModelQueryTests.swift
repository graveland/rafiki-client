import Foundation
import RafikiSDK
import Testing

@testable import RafikiKit

@Suite struct ModelQueryTests {
    private func row(
        _ id: String, name: String = "", price: Double? = nil, context: Int32? = nil,
        params: [String] = [], modalities: [String] = [], agentic: Double? = nil,
        intelligence: Double? = nil
    ) -> Rafiki_V1_ModelRow {
        .with {
            $0.id = id
            let parts = id.split(separator: "/", maxSplits: 1)
            $0.provider = String(parts[0])
            $0.model = String(parts.last!)
            $0.name = name
            if let price {
                $0.promptUsd = price / 1e6
                $0.completionUsd = price * 5 / 1e6
            }
            if let context { $0.contextWindow = context }
            $0.supportedParameters = params
            $0.inputModalities = modalities
            if let agentic { $0.agenticIndex = agentic }
            if let intelligence { $0.intelligenceIndex = intelligence }
        }
    }

    private var rows: [Rafiki_V1_ModelRow] {
        [
            row("ollama/qwen"),
            row(
                "anthropic/claude-opus-5-6", name: "Claude Opus 5.6", price: 4, context: 1_000_000,
                params: ["tools", "reasoning"], modalities: ["text", "image"], intelligence: 65),
            row(
                "openrouter/x/tiny", name: "Tiny", price: 0, context: 32_000, params: ["stop"],
                modalities: ["text"]),
            row(
                "openrouter/z/glm", name: "GLM", price: 0.5, context: 200_000, params: ["tools"],
                modalities: ["text"], agentic: 50, intelligence: 40),
        ]
    }

    private func ids(_ change: (inout ModelQuery) -> Void) -> [String] {
        var query = ModelQuery()
        change(&query)
        return query.apply(to: rows).map(\.model)
    }

    @Test func modelsKnownNotToCallToolsAreLeftOutAndUnknownOnesStay() {
        #expect(ids { _ in } == ["z/glm", "claude-opus-5-6", "qwen"])
        #expect(ids { $0.tools = false }.contains("x/tiny"))
    }

    @Test func everyWordMustMatchAndPunctuationDoesNotCount() {
        #expect(ids { $0.text = "opus 5.6" } == ["claude-opus-5-6"])
        #expect(ids { $0.text = "OPUS5.6" } == ["claude-opus-5-6"])
        #expect(ids { $0.text = "opus-5.6" } == ["claude-opus-5-6"])
        #expect(ids { $0.text = "opus glm" }.isEmpty)
        #expect(ids { $0.text = "..." }.isEmpty)
        #expect(ids { $0.text = "  " }.count == 3)
    }

    @Test func anExactIDComesFirst() {
        var query = ModelQuery()
        query.text = "gpt"
        let found = query.apply(to: [row("oa/gpt-pro", agentic: 90), row("oa/gpt")])
        #expect(found.map(\.model) == ["gpt", "gpt-pro"])
    }

    @Test func filtersKeepModelsTheCatalogDoesNotDescribe() {
        #expect(ids { $0.maxPrice = 1 } == ["z/glm", "qwen"])
        #expect(ids { $0.minContext = 400_000 } == ["claude-opus-5-6", "qwen"])
        #expect(ids { $0.vision = true } == ["claude-opus-5-6", "qwen"])
        #expect(ids { $0.reasoning = true } == ["claude-opus-5-6", "qwen"])
        #expect(ids { $0.provider = "ollama" } == ["qwen"])
        #expect(
            ids {
                $0.maxPrice = 0
                $0.tools = false
            } == ["qwen", "x/tiny"])
    }

    @Test func missingValuesSortLastInBothDirections() {
        for sort in [ModelQuery.Sort.recommended, .cheapest, .context, .intelligence] {
            #expect(ids { $0.sort = sort }.last == "qwen", "\(sort)")
        }
        #expect(ids { $0.sort = .cheapest } == ["z/glm", "claude-opus-5-6", "qwen"])
        #expect(ids { $0.sort = .name } == ["claude-opus-5-6", "z/glm", "qwen"])
    }

    @Test func clearingKeepsTheOrder() {
        var query = ModelQuery()
        query.sort = .cheapest
        query.text = "x"
        #expect(!query.hasFilters)
        query.vision = true
        #expect(query.hasFilters)
        query.clear()
        #expect(query.sort == .cheapest && query.text.isEmpty && !query.hasFilters)
    }

    @Test func theSummaryHoldsOnlyWhatIsKnown() {
        #expect(ModelFacts.summary(rows[0]).isEmpty)
        #expect(ModelFacts.summary(rows[1]) == "1M context \u{00B7} $4 in, $20 out per M")
        #expect(ModelFacts.summary(rows[2]) == "32K context \u{00B7} free")
        #expect(ModelFacts.summary(rows[3]) == "200K context \u{00B7} $0.5 in, $2.5 out per M")
    }
}
