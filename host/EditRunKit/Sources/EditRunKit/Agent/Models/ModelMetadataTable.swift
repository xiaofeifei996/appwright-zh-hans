import Foundation

/// What providers' model lists don't say: prices (only OpenRouter publishes them through its API), plus context
/// window and image support for providers whose lists carry IDs only. Keyed by model-ID prefix and matched by the
/// longest prefix that ends at the ID's end or a "-" (so "claude-opus-5-5" matches "claude-opus-5-5-20261101" but
/// not "claude-opus-5-50"). A model that matches no row gets `defaultContextWindow`, no images and no price.
public enum ModelMetadataTable {
    public static let defaultContextWindow = 128_000
    /// The newest Opus-family model this build knows: the new-chat default until Anthropic's list has been fetched
    /// (an upgraded install has a key but no stored pick and no cached list). Keep it on the newest Opus row below.
    public static let newestOpusID = "claude-opus-5-5"

    struct Row: Sendable {
        let provider: ModelProvider
        let prefix: String
        var displayName: String?
        var prices: ModelPrices?
        var contextWindow: Int?
        var supportsImages: Bool?
        var isReasoning: Bool?
    }

    /// Anthropic prices; cache prices follow `Pricing`'s multipliers (5-minute writes at 1.25×, reads at 0.05×).
    private static func anthropic(_ input: Double, _ output: Double) -> ModelPrices {
        ModelPrices(inputPerMTok: input, outputPerMTok: output,
                    cacheReadPerMTok: input * Pricing.cacheReadMultiplier, cacheWritePerMTok: input * Pricing.cacheWriteMultiplier)
    }

    private static func cached(_ input: Double, _ cachedInput: Double?, _ output: Double) -> ModelPrices {
        ModelPrices(inputPerMTok: input, outputPerMTok: output, cacheReadPerMTok: cachedInput)
    }

    static let rows: [Row] = [
        // Anthropic 5.5 family: today's `Pricing` rates. Context 1M on every 5.5 model, with no beta header
        // (https://platform.claude.com/docs/en/build-with-claude/context-windows). The list (`GET /v1/models`, checked
        // 2026-12-08 at https://platform.claude.com/docs/en/api/models/list) carries window, name and image support;
        // these values only cover a list that hasn't loaded.
        Row(provider: .anthropic, prefix: "claude-opus-5-5", displayName: "Opus 5.5", prices: anthropic(4, 20),
            contextWindow: 1_000_000, supportsImages: true, isReasoning: true),
        Row(provider: .anthropic, prefix: "claude-sonnet-5-5", displayName: "Sonnet 5.5", prices: anthropic(2, 10),
            contextWindow: 1_000_000, supportsImages: true, isReasoning: true),
        Row(provider: .anthropic, prefix: "claude-haiku-5-5", displayName: "Haiku 5.5", prices: anthropic(0.10, 0.50),
            contextWindow: 1_000_000, supportsImages: true, isReasoning: true),

        // OpenAI, Standard tier, short-context (≤272K input) rates, from https://developers.openai.com/api/docs/pricing
        // (checked 2026-12-08). Context and image support from https://developers.openai.com/api/docs/models and the
        // per-model pages (checked 2026-12-08); rows whose window the docs don't state leave it to the 128k default.
        Row(provider: .openai, prefix: "gpt-6.2-astra", prices: cached(8, 0.40, 40), contextWindow: 1_050_000, supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-6.2-sol", prices: cached(2, 0.10, 10), contextWindow: 1_050_000, supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-6.1-terra", prices: cached(1, 0.05, 5), contextWindow: 1_050_000, supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-6.1-sol", prices: cached(2, 0.10, 10), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-6-astra", prices: cached(10, 1.00, 50), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-6-sol", prices: cached(2, 0.20, 10), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-6-luna", prices: cached(0.10, 0.01, 0.50), contextWindow: 1_050_000, supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5.6-sol", prices: cached(5, 0.50, 30), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5.6-terra", prices: cached(2, 0.20, 12), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5.6-luna", prices: cached(0.20, 0.02, 1.20), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5.5", prices: cached(5, 0.50, 30), contextWindow: 1_050_000, supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5.5-pro", prices: cached(30, nil, 180), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5.4", prices: cached(2.50, 0.25, 15), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5.4-pro", prices: cached(30, nil, 180), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5.4-mini", prices: cached(0.75, 0.075, 4.50), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5.4-nano", prices: cached(0.20, 0.02, 1.25), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5.2", prices: cached(1.75, 0.175, 14), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5.2-pro", prices: cached(21, nil, 168), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5.1", prices: cached(1.25, 0.125, 10), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5", prices: cached(1.25, 0.125, 10), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5-mini", prices: cached(0.25, 0.025, 2), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5-nano", prices: cached(0.05, 0.005, 0.40), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-5-pro", prices: cached(15, nil, 120), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "gpt-4.1", prices: cached(2, 0.50, 8), supportsImages: true, isReasoning: false),
        Row(provider: .openai, prefix: "gpt-4.1-mini", prices: cached(0.40, 0.10, 1.60), supportsImages: true, isReasoning: false),
        Row(provider: .openai, prefix: "gpt-4o", prices: cached(2.50, 1.25, 10), supportsImages: true, isReasoning: false),
        Row(provider: .openai, prefix: "gpt-4o-mini", prices: cached(0.15, 0.075, 0.60), supportsImages: true, isReasoning: false),
        Row(provider: .openai, prefix: "o3", prices: cached(2, 0.50, 8), supportsImages: true, isReasoning: true),
        Row(provider: .openai, prefix: "o3-pro", prices: cached(20, nil, 80), supportsImages: true, isReasoning: true),

        // DeepSeek, from https://api-docs.deepseek.com/quick_start/pricing (checked 2026-12-08). Peak rates, the
        // higher of the two, so the eval budget cap never under-counts. Both models: 1M context.
        // `deepseek-v4-flash` is a legacy ID now served and billed as Flash.
        Row(provider: .deepseek, prefix: "deepseek-flash", prices: cached(0.30, 0.006, 1.20), contextWindow: 1_000_000, supportsImages: true, isReasoning: true),
        Row(provider: .deepseek, prefix: "deepseek-v4-flash", prices: cached(0.30, 0.006, 1.20), contextWindow: 1_000_000, supportsImages: true, isReasoning: true),
        Row(provider: .deepseek, prefix: "deepseek-v4-pro", prices: cached(1.32, 0.044, 3.96), contextWindow: 1_000_000, supportsImages: false, isReasoning: true),
    ]

    /// The row for `id`, if any: the longest prefix that ends at the ID's end or at a "-".
    static func row(provider: ModelProvider, id: String) -> Row? {
        rows.filter { $0.provider == provider && matches(id, prefix: $0.prefix) }
            .max { $0.prefix.count < $1.prefix.count }
    }

    private static func matches(_ id: String, prefix: String) -> Bool {
        id == prefix || id.hasPrefix(prefix + "-")
    }

    /// Merges, in order: the list's values, then the table's, then the defaults.
    public static func resolve(provider: ModelProvider, id: String, listEntry: ModelListEntry? = nil) -> AgentModel {
        let row = row(provider: provider, id: id)
        return AgentModel(
            provider: provider, id: id,
            displayName: listEntry?.displayName ?? row?.displayName ?? id,
            contextWindow: listEntry?.contextWindow ?? row?.contextWindow ?? defaultContextWindow,
            prices: listEntry?.prices ?? row?.prices,
            supportsImages: listEntry?.supportsImages ?? row?.supportsImages ?? false,
            isReasoning: listEntry?.isReasoning ?? row?.isReasoning ?? false)
    }
}
