import Foundation

/// The two request formats the agent speaks.
public enum WireFormat: String, Codable, CaseIterable, Sendable {
    case claudeMessages, openAIChat

    public var displayName: String {
        switch self {
        case .claudeMessages: "Claude Messages"
        case .openAIChat: "OpenAI Chat Completions"
        }
    }
}

/// Where a provider's model list lives and how its key is sent. A key is only ever sent to `host`.
public struct ProviderEndpoint: Hashable, Sendable {
    public enum Auth: Hashable, Sendable {
        /// `x-api-key` plus `anthropic-version` (Anthropic and Claude-format custom endpoints).
        case xAPIKey
        case bearer
    }

    public enum ListShape: Hashable, Sendable { case anthropic, idsOnly, openRouter }

    public let provider: ModelProvider
    /// The model-list URL, query included.
    public let listURL: URL
    public let auth: Auth
    public let shape: ListShape

    public var host: String? { listURL.host }

    /// The model list's disk-cache key. A custom endpoint's includes its URL, so changing it drops the old list.
    public var cacheKey: String { provider == .custom ? "custom|\(listURL.absoluteString)" : provider.rawValue }

    public static let anthropic = ProviderEndpoint(provider: .anthropic, listURL: URL(string: "https://api.anthropic.com/v1/models?limit=1000")!,
                                                   auth: .xAPIKey, shape: .anthropic)
    public static let openAI = ProviderEndpoint(provider: .openai, listURL: URL(string: "https://api.openai.com/v1/models")!,
                                                auth: .bearer, shape: .idsOnly)
    /// DeepSeek chats on its Claude-format base, but lists models on the OpenAI-format one
    /// (https://api-docs.deepseek.com/api/list-models, checked 2026-12-08).
    public static let deepSeek = ProviderEndpoint(provider: .deepseek, listURL: URL(string: "https://api.deepseek.com/models")!,
                                                  auth: .bearer, shape: .idsOnly)
    public static let openRouter = ProviderEndpoint(provider: .openrouter,
                                                    listURL: URL(string: "https://openrouter.ai/api/v1/models?supported_parameters=tools")!,
                                                    auth: .bearer, shape: .openRouter)

    /// A user's server. An OpenAI-format base already ends in its version ("…/v1"), so the list is `base/models`; a
    /// Claude-format base is the host root, like Anthropic's, so the list is `base/v1/models`.
    public static func custom(baseURL: URL, format: WireFormat) -> ProviderEndpoint {
        let path = format == .openAIChat ? "models" : "v1/models"
        return ProviderEndpoint(provider: .custom, listURL: baseURL.appendingPathComponent(path),
                                auth: format == .openAIChat ? .bearer : .xAPIKey, shape: .idsOnly)
    }

    /// The built-in endpoint for a provider; nil for `.custom`, which needs its configuration.
    public static func builtIn(_ provider: ModelProvider) -> ProviderEndpoint? {
        switch provider {
        case .anthropic: .anthropic
        case .openai: .openAI
        case .deepseek: .deepSeek
        case .openrouter: .openRouter
        case .custom: nil
        }
    }
}
