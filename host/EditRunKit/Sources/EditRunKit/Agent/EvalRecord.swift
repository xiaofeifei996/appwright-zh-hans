import Foundation

/// `eval.json`: the eval's per-run results and summary. Rewritten after every run so a crash keeps what ran.
public struct EvalRecord: Codable, Equatable, Sendable {
    public static let currentSchema = 2

    public enum Status: String, Codable, Sendable {
        case running, completed, cancelled
        /// The next run would have started at or past the budget cap; the rest are recorded as skipped.
        case stoppedByBudget = "stopped_by_budget"
        case needsKey = "needs_key"
    }

    public let schema: Int
    public let model: String
    /// Nil in records saved before providers existed, which were all Anthropic's. Additive, so the schema stays 2.
    public let provider: ModelProvider?
    public let status: Status
    public let promptCount: Int
    public let repetitions: Int
    public let budgetUSD: Double
    public let results: [EvalResult]
    public let summary: EvalSummary

    public var resolvedProvider: ModelProvider { provider ?? .anthropic }

    public init(model: String, provider: ModelProvider? = nil, status: Status, promptCount: Int, repetitions: Int = 1, budgetUSD: Double = 0,
                results: [EvalResult]) {
        schema = Self.currentSchema
        self.model = model; self.provider = provider; self.status = status; self.promptCount = promptCount
        self.repetitions = repetitions; self.budgetUSD = budgetUSD
        self.results = results; self.summary = EvalSummary.make(results)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> EvalRecord {
        try JSONDecoder().decode(EvalRecord.self, from: data)
    }
}

/// A rough cost range shown before an eval starts, since it spends the user's credits. The per-app token counts
/// are a guess, not a measurement; the UI says so.
public enum EvalCostEstimate {
    public static let lowPerApp = TokenUsage(input: 30_000, output: 8_000, cacheRead: 15_000)
    public static let highPerApp = TokenUsage(input: 200_000, output: 30_000, cacheRead: 60_000)
    public static let assumption = "Rough guess: assumes 30k–200k input and 8k–30k output tokens per app. Real runs vary."

    /// Nil for a model with no prices.
    public static func range(prices: ModelPrices?, apps: Int) -> ClosedRange<Double>? {
        guard let low = Pricing.cost(lowPerApp, prices: prices),
              let high = Pricing.cost(highPerApp, prices: prices) else { return nil }
        return (low * Double(apps))...(high * Double(apps))
    }

    public static func range(model: AgentModel, apps: Int) -> ClosedRange<Double>? { range(prices: model.prices, apps: apps) }

    /// "$2.83–$14.12", or "unknown" for an unpriced model.
    public static func text(model: AgentModel, apps: Int) -> String {
        guard let r = range(model: model, apps: apps) else { return "unknown" }
        return "\(Pricing.format(r.lowerBound))–\(Pricing.format(r.upperBound))"
    }
}

public enum EvalPresentation {
    /// "1 build · 4 turns · 12k in · 3k out · $0.12 · 38s". Each "·" is glued to the part before it with a no-break
    /// space, so a wrapped line never starts with one.
    public static func detail(_ r: EvalResult) -> String {
        [AgentFormat.count(r.buildAttempts, "build"), AgentFormat.count(r.turns, "turn"),
         "\(AgentFormat.tokens(r.usage.input)) in", "\(AgentFormat.tokens(r.usage.output)) out",
         Pricing.format(r.costUSD), AgentFormat.duration(r.seconds)].joined(separator: "\u{00A0}· ")
    }

    /// "Two Player Tic 2/3": the prompt's short name and its passes over the runs that happened.
    public static func tally(_ t: EvalSummary.PromptTally) -> String {
        "\(AgentProjectName.derive(t.prompt, existing: [])) \(t.passed)/\(t.ran)"
    }
}
