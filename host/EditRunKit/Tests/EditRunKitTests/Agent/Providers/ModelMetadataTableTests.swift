import Testing
import Foundation
@testable import EditRunKit

/// Prices are decimal USD sums; this only absorbs floating-point rounding.
private let rounding = 1e-9

@Suite struct ModelMetadataTableTests {
    @Test func theLongestMatchingPrefixWins() {
        let mini = ModelMetadataTable.resolve(provider: .openai, id: "gpt-5.4-mini-2026-03-17")
        let full = ModelMetadataTable.resolve(provider: .openai, id: "gpt-5.4")
        #expect(mini.prices?.inputPerMTok != full.prices?.inputPerMTok)
        #expect(mini.prices != nil && full.prices != nil)
    }

    @Test func aPrefixOnlyMatchesAtAHyphenBoundary() {
        let model = ModelMetadataTable.resolve(provider: .anthropic, id: "claude-opus-5-50")
        #expect(model.prices == nil)
    }

    @Test func anUnmatchedIDGetsTheDefaults() {
        let model = ModelMetadataTable.resolve(provider: .openai, id: "llama-3-70b")
        #expect(model.contextWindow == 128_000)
        #expect(model.supportsImages == false)
        #expect(model.prices == nil)
        #expect(model.displayName == "llama-3-70b")
        #expect(model.provider == .openai)
    }

    @Test func rowsAreScopedToTheirProvider() {
        #expect(ModelMetadataTable.resolve(provider: .custom, id: "gpt-5.5").prices == nil)
    }

    @Test func listValuesOverrideTheTable() {
        let entry = ModelListEntry(id: "gpt-5.5", displayName: "Five", contextWindow: 5_000, supportsImages: false,
                                   prices: ModelPrices(inputPerMTok: 1, outputPerMTok: 2), isReasoning: false)
        let model = ModelMetadataTable.resolve(provider: .openai, id: "gpt-5.5", listEntry: entry)
        #expect(model.displayName == "Five")
        #expect(model.contextWindow == 5_000)
        #expect(model.supportsImages == false)
        #expect(model.isReasoning == false)
        #expect(model.prices == ModelPrices(inputPerMTok: 1, outputPerMTok: 2))
    }

    @Test func missingListValuesFallBackToTheTable() {
        let entry = ModelListEntry(id: "gpt-5.5")
        let model = ModelMetadataTable.resolve(provider: .openai, id: "gpt-5.5", listEntry: entry)
        #expect(model.prices != nil)
        #expect(model.supportsImages)
        #expect(model.contextWindow > 128_000)
    }

    @Test func anthropicCachePricesFollowTodaysMultipliers() throws {
        let prices = try #require(ModelMetadataTable.resolve(provider: .anthropic, id: "claude-opus-5-5").prices)
        #expect(abs(prices.inputPerMTok - 4) < rounding)
        #expect(abs(prices.outputPerMTok - 20) < rounding)
        #expect(abs((prices.cacheReadPerMTok ?? -1) - 4 * Pricing.cacheReadMultiplier) < rounding)
        #expect(abs((prices.cacheWritePerMTok ?? -1) - 4 * Pricing.cacheWriteMultiplier) < rounding)
    }

    @Test func anthropicModelsKeepTheirWindowAndImagesOffline() {
        let model = ModelMetadataTable.resolve(provider: .anthropic, id: "claude-sonnet-5-5")
        #expect(model.contextWindow == 1_000_000)
        #expect(model.supportsImages)
    }
}
