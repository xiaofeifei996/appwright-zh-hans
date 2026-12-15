import Testing
import Foundation
@testable import EditRunKit

private let rounding = 1e-9

@Suite struct ModelListParserTests {
    @Test func anthropicReadsNameWindowCapabilitiesAndPaging() throws {
        let page = try ModelListParser.anthropic(ProviderFixtures.data("anthropic-models-page1.json"))
        #expect(page.entries.map(\.id) == ["claude-opus-5-5", "claude-sonnet-5-5"])
        let opus = page.entries[0]
        #expect(opus.displayName == "Claude Opus 5.5")
        #expect(opus.contextWindow == 1_000_000)
        #expect(opus.supportsImages == true)
        #expect(opus.isReasoning == true)
        #expect(opus.family == "opus")
        #expect(opus.created == ISO8601DateFormatter().date(from: "2026-09-21T00:00:00Z"))
        #expect(page.nextCursor == "claude-sonnet-5-5")
    }

    @Test func anthropicLastPageHasNoCursorAndToleratesMissingFields() throws {
        let page = try ModelListParser.anthropic(ProviderFixtures.data("anthropic-models-page2.json"))
        #expect(page.nextCursor == nil)
        let old = try #require(page.entries.first)
        #expect(old.contextWindow == nil) // 0 means unknown
        #expect(old.supportsImages == nil)
        #expect(old.created != nil) // fractional seconds
    }

    @Test func openAIStyleListsCarryIDsOnly() throws {
        let entries = try ModelListParser.idsOnly(ProviderFixtures.data("deepseek-models.json"))
        #expect(entries == [ModelListEntry(id: "deepseek-flash"), ModelListEntry(id: "deepseek-v4-pro")])
    }

    @Test func openAINonChatFamiliesAreHidden() throws {
        let entries = ModelListParser.chatModels(try ModelListParser.idsOnly(ProviderFixtures.data("openai-models.json")))
        #expect(entries.map(\.id) == ["gpt-5.5", "gpt-5.4-mini", "gpt-4.1"])
    }

    @Test func openRouterReadsPricesWindowImagesAndReasoning() throws {
        let entries = try ModelListParser.openRouter(ProviderFixtures.data("openrouter-models.json"))
        let gpt = try #require(entries.first { $0.id == "openai/gpt-5.5" })
        #expect(gpt.displayName == "OpenAI: GPT-5.5")
        #expect(gpt.contextWindow == 1_050_000)
        #expect(gpt.supportsImages == true)
        #expect(gpt.isReasoning == true)
        let prices = try #require(gpt.prices)
        #expect(abs(prices.inputPerMTok - 5) < rounding)
        #expect(abs(prices.outputPerMTok - 30) < rounding)
        #expect(abs((prices.cacheReadPerMTok ?? -1) - 0.5) < rounding)

        let llama = try #require(entries.first { $0.id == "meta-llama/llama-4-maverick" })
        #expect(llama.supportsImages == false)
        #expect(llama.isReasoning == false)
        #expect(llama.prices?.cacheReadPerMTok == nil)
    }

    @Test func routerAndMalformedPricesBecomeNil() throws {
        let entries = try ModelListParser.openRouter(ProviderFixtures.data("openrouter-models.json"))
        #expect(entries.first { $0.id == "openrouter/auto" }?.prices == nil)
        let weird = try #require(entries.first { $0.id == "weird/malformed-price" })
        #expect(weird.prices == nil)
        #expect(weird.contextWindow == nil)
    }

    @Test func aPriceThatOverflowsWhenScaledIsNil() {
        #expect(ModelListParser.perMTok("1e303") == nil, "1e303 × 1e6 is infinite")
        #expect(ModelListParser.perMTok("0.000003") == 3)
    }

    @Test func aBodyThatIsNotAListThrows() {
        #expect(throws: (any Error).self) { try ModelListParser.idsOnly(Data("<html>".utf8)) }
    }
}

@Suite struct ModelCatalogDefaultTests {
    private func entry(_ id: String, family: String? = nil, created: TimeInterval? = nil) -> ModelListEntry {
        ModelListEntry(id: id, created: created.map(Date.init(timeIntervalSince1970:)), family: family)
    }

    @Test func picksTheNewestOpusFamilyModel() {
        let list = [entry("claude-sonnet-9", family: "sonnet", created: 300),
                    entry("claude-opus-4-1", family: "opus", created: 100),
                    entry("claude-opus-5-5", family: "opus", created: 200)]
        #expect(ModelCatalog.defaultModelID(in: list, lastUsed: "claude-haiku-5-5") == "claude-opus-5-5")
    }

    @Test func withoutDatesTheFirstOpusInListOrderWins() {
        let list = [entry("claude-haiku-x", family: "haiku"), entry("claude-opus-b", family: "opus"), entry("claude-opus-a", family: "opus")]
        #expect(ModelCatalog.defaultModelID(in: list, lastUsed: nil) == "claude-opus-b")
    }

    @Test func anUnloadedListFallsBackToTheLastUsedID() {
        #expect(ModelCatalog.defaultModelID(in: [], lastUsed: "claude-sonnet-5-5") == "claude-sonnet-5-5")
        #expect(ModelCatalog.defaultModelID(in: [], lastUsed: nil) == nil)
    }
}
