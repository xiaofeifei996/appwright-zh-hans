import Foundation

/// Where Claude-format (Anthropic Messages) requests go, and which of Anthropic's own extras the host gets.
public struct ClaudeEndpoint: Hashable, Sendable {
    public enum Auth: Hashable, Sendable {
        /// `x-api-key` plus `anthropic-version`.
        case xAPIKey
        case bearer
    }

    /// The `thinking` setting a host gets.
    public enum Thinking: Hashable, Sendable {
        /// Anthropic: adaptive with summarized display (and `drop_block` when asked).
        case adaptiveSummarized
        /// DeepSeek treats adaptive as enabled and ignores the rest
        /// (https://api-docs.deepseek.com/guides/anthropic_api, checked 2026-12-08).
        case enabled
        /// A custom server: left out, since a server may reject a form it doesn't know.
        case omitted
    }

    /// The host root; requests go to `baseURL/v1/messages`.
    public let baseURL: URL
    public let auth: Auth
    /// Only Anthropic gets beta headers, server-side fallback, strict tools, `cache_control`, eager input streaming,
    /// `drop_block` and the thinking-signature retry.
    public let isAnthropic: Bool
    public let thinking: Thinking
    /// Whether `output_config.effort` is sent. DeepSeek supports it; a custom server may not.
    public let sendsEffort: Bool
    /// A custom server may need no key; the others refuse a request without one before sending it.
    public var requiresKey = true

    public static let anthropic = ClaudeEndpoint(baseURL: URL(string: "https://api.anthropic.com")!, auth: .xAPIKey,
                                                 isAnthropic: true, thinking: .adaptiveSummarized, sendsEffort: true)
    /// DeepSeek's Claude-format endpoint takes `x-api-key` and ignores `anthropic-version`
    /// (https://api-docs.deepseek.com/guides/anthropic_api, checked 2026-12-08).
    public static let deepSeek = ClaudeEndpoint(baseURL: URL(string: "https://api.deepseek.com/anthropic")!, auth: .xAPIKey,
                                                isAnthropic: false, thinking: .enabled, sendsEffort: true)

    /// A user's Claude-format server (LiteLLM and most proxies take `x-api-key` plus `anthropic-version`).
    public static func custom(_ baseURL: URL) -> ClaudeEndpoint {
        ClaudeEndpoint(baseURL: baseURL, auth: .xAPIKey, isAnthropic: false, thinking: .omitted, sendsEffort: false,
                       requiresKey: false)
    }

    public var messagesURL: URL { baseURL.appendingPathComponent("v1/messages") }
}
