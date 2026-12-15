import Foundation

/// Estimated API cost. List prices change, so the UI labels every figure as an estimate.
public enum Pricing {
    /// Anthropic cache writes (5-minute ephemeral) cost this multiple of the input rate. An estimate, not a quoted price.
    public static let cacheWriteMultiplier = 1.25
    /// Anthropic cache reads cost this fraction of the input rate.
    public static let cacheReadMultiplier = 0.05

    /// Cost in USD for one turn's usage, or nil when the model has no price. A missing cache price is charged at
    /// the input rate.
    public static func cost(_ usage: TokenUsage, prices: ModelPrices?) -> Double? {
        guard let p = prices else { return nil }
        let perMillion = 1_000_000.0
        return (Double(usage.input) * p.inputPerMTok
            + Double(usage.output) * p.outputPerMTok
            + Double(usage.cacheRead) * (p.cacheReadPerMTok ?? p.inputPerMTok)
            + Double(usage.cacheWrite) * (p.cacheWritePerMTok ?? p.inputPerMTok)) / perMillion
    }

    public static func format(_ usd: Double?) -> String {
        guard let usd else { return "—" }
        return String(format: "$%.2f", usd)
    }
}

/// Which prices a turn is charged at.
public enum PriceBook {
    /// Anthropic can serve a turn on another model (server-side fallback), so its turns are priced by the model that
    /// served them, from the table: nil for a model missing from it. Other hosts don't fall back, so their turns are
    /// priced by the chat's model.
    public static func prices(served: String, chat: AgentModel) -> ModelPrices? {
        guard chat.provider == .anthropic else { return chat.prices }
        return ModelMetadataTable.row(provider: .anthropic, id: served)?.prices
    }

    /// The turn's cost, or nil when it is unpriced: no price for the model, or no usage reported.
    public static func cost(of turn: AgentTurn, chat: AgentModel) -> Double? {
        guard !turn.usageMissing else { return nil }
        return Pricing.cost(turn.usage, prices: prices(served: turn.servedModel, chat: chat))
    }
}
