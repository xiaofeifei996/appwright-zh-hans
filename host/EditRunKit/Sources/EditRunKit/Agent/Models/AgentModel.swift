import Foundation

/// Who serves a model. The wire format and host follow from this (`AgentBackendFactory`).
public enum ModelProvider: String, Codable, CaseIterable, Sendable {
    case anthropic, openai, deepseek, openrouter, custom

    public var displayName: String {
        switch self {
        case .anthropic: "Anthropic"
        case .openai: "OpenAI"
        case .deepseek: "DeepSeek"
        case .openrouter: "OpenRouter"
        case .custom: "Custom"
        }
    }
}

/// List prices in USD per million tokens. A missing cache price is charged at the input rate.
public struct ModelPrices: Hashable, Codable, Sendable {
    public var inputPerMTok: Double
    public var outputPerMTok: Double
    public var cacheReadPerMTok: Double?
    public var cacheWritePerMTok: Double?

    public init(inputPerMTok: Double, outputPerMTok: Double, cacheReadPerMTok: Double? = nil, cacheWritePerMTok: Double? = nil) {
        self.inputPerMTok = inputPerMTok; self.outputPerMTok = outputPerMTok
        self.cacheReadPerMTok = cacheReadPerMTok; self.cacheWritePerMTok = cacheWritePerMTok
    }
}

/// A model the agent can run on, with the capabilities the runner reads: its context window, prices and whether
/// it takes images. Built from the provider's model list plus `ModelMetadataTable` (`ModelMetadataTable.resolve`).
public struct AgentModel: Hashable, Codable, Sendable {
    public var provider: ModelProvider
    public var id: String
    public var displayName: String
    public var contextWindow: Int
    /// Nil when no price is known: the model's turns are unpriced and it can't run an eval.
    public var prices: ModelPrices?
    public var supportsImages: Bool
    /// Reasoning models get high effort on OpenAI-format requests.
    public var isReasoning: Bool

    public init(provider: ModelProvider, id: String, displayName: String, contextWindow: Int, prices: ModelPrices?,
                supportsImages: Bool, isReasoning: Bool) {
        self.provider = provider; self.id = id; self.displayName = displayName; self.contextWindow = contextWindow
        self.prices = prices; self.supportsImages = supportsImages; self.isReasoning = isReasoning
    }

    /// Unique across providers: the same ID can be offered by more than one (OpenAI and a custom proxy).
    public var key: String { "\(provider.rawValue)/\(id)" }
}

/// One model as a provider's list reports it. Every field but the ID is optional: most lists carry IDs only.
public struct ModelListEntry: Hashable, Codable, Sendable {
    public var id: String
    public var displayName: String?
    public var contextWindow: Int?
    public var supportsImages: Bool?
    public var prices: ModelPrices?
    public var isReasoning: Bool?
    /// Release time, for picking the newest model of a family.
    public var created: Date?
    /// The provider's model line ("opus", "sonnet") where it says; Anthropic only.
    public var family: String?

    public init(id: String, displayName: String? = nil, contextWindow: Int? = nil, supportsImages: Bool? = nil,
                prices: ModelPrices? = nil, isReasoning: Bool? = nil, created: Date? = nil, family: String? = nil) {
        self.id = id; self.displayName = displayName; self.contextWindow = contextWindow
        self.supportsImages = supportsImages; self.prices = prices; self.isReasoning = isReasoning
        self.created = created; self.family = family
    }
}

/// A model by provider and ID, before its metadata is resolved.
public struct ModelRef: Hashable, Sendable {
    public let provider: ModelProvider
    public let id: String
    public init(provider: ModelProvider, id: String) { self.provider = provider; self.id = id }
}
