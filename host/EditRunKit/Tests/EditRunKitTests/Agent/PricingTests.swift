import Testing
import Foundation
@testable import EditRunKit

/// Prices are decimal USD sums of exact binary-ish inputs; this only absorbs floating-point rounding.
private let rounding = 1e-9

private func usd(_ input: Int = 0, _ output: Int = 0, read: Int = 0, write: Int = 0, model: String) -> Double? {
    Pricing.cost(TokenUsage(input: input, output: output, cacheRead: read, cacheWrite: write),
                 prices: PriceBook.prices(served: model, chat: .opus))
}

@Suite struct PricingTests {
    @Test func opusRates() {
        #expect(abs(usd(1_000_000, model: "claude-opus-5-5")! - 4) < rounding)
        #expect(abs(usd(0, 1_000_000, model: "claude-opus-5-5")! - 20) < rounding)
    }

    @Test func sonnetRates() {
        #expect(abs(usd(1_000_000, model: "claude-sonnet-5-5")! - 2) < rounding)
        #expect(abs(usd(0, 1_000_000, model: "claude-sonnet-5-5")! - 10) < rounding)
    }

    @Test func haikuRates() {
        #expect(abs(usd(1_000_000, model: "claude-haiku-5-5")! - 0.10) < rounding)
        #expect(abs(usd(0, 1_000_000, model: "claude-haiku-5-5")! - 0.50) < rounding)
    }

    @Test func cacheReadsCostFivePercentOfInput() {
        #expect(abs(usd(read: 1_000_000, model: "claude-opus-5-5")! - 0.20) < rounding)
        #expect(abs(usd(read: 1_000_000, model: "claude-haiku-5-5")! - 0.005) < rounding)
    }

    @Test func cacheWritesUseTheNamedMultiplierOnTheInputRate() {
        let expected = 4 * Pricing.cacheWriteMultiplier
        #expect(abs(usd(write: 1_000_000, model: "claude-opus-5-5")! - expected) < rounding)
        #expect(Pricing.cacheWriteMultiplier == 1.25)
    }

    @Test func componentsAddUp() {
        let cost = usd(1_000_000, 1_000_000, read: 1_000_000, write: 1_000_000, model: "claude-sonnet-5-5")!
        #expect(abs(cost - (2 + 10 + 0.1 + 2.5)) < rounding)
    }

    @Test func datedModelIDsMatchTheirFamily() {
        #expect(usd(1_000_000, model: "claude-opus-5-5-20261101") != nil)
    }

    @Test func unknownModelsHaveNoPrice() {
        #expect(usd(1, model: "some-other-model") == nil)
        #expect(usd(1, model: "claude-opus-5-50") == nil)
    }

    @Test func noPricesMeansNoCost() {
        #expect(Pricing.cost(TokenUsage(input: 1, output: 1), prices: nil) == nil)
    }

    @Test func missingCachePricesAreChargedAtTheInputRate() {
        let prices = ModelPrices(inputPerMTok: 3, outputPerMTok: 9)
        let cost = Pricing.cost(TokenUsage(cacheRead: 1_000_000, cacheWrite: 1_000_000), prices: prices)!
        #expect(abs(cost - 6) < rounding)
    }

    @Test func otherProvidersPriceByTheRequestedModel() {
        let chat = AgentModel(provider: .openrouter, id: "openai/gpt-5.5", displayName: "GPT", contextWindow: 1,
                              prices: ModelPrices(inputPerMTok: 5, outputPerMTok: 30), supportsImages: true, isReasoning: true)
        #expect(PriceBook.prices(served: "openai/gpt-5.5-2026-11-01", chat: chat) == chat.prices)
        #expect(PriceBook.prices(served: "", chat: chat) == chat.prices)
    }

    @Test func anthropicPricesTheModelThatServedTheTurn() {
        #expect(PriceBook.prices(served: "claude-haiku-5-5", chat: .opus) == AgentModel.haiku.prices)
    }

    @Test func formattedCostShowsADashWhenUnknown() {
        #expect(Pricing.format(nil) == "—")
        #expect(Pricing.format(0.1234) == "$0.12")
    }
}
