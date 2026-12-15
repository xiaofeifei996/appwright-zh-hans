import Foundation

/// Parses providers' model lists. One pure function per wire shape; unknown fields are ignored and a malformed value
/// becomes nil rather than failing the list.
public enum ModelListParser {
    public struct AnthropicPage: Equatable, Sendable {
        public let entries: [ModelListEntry]
        /// The `after_id` for the next page, or nil on the last one.
        public let nextCursor: String?
    }

    /// Anthropic `GET /v1/models` (https://platform.claude.com/docs/en/api/models/list, checked 2026-12-08): newest
    /// first, `display_name`, `max_input_tokens`, `capabilities.image_input`, `capabilities.thinking`/`effort`,
    /// `line`, `created_at`, and `has_more` with `last_id` for paging.
    public static func anthropic(_ data: Data) throws -> AnthropicPage {
        let list = try JSONDecoder().decode(AnthropicList.self, from: data)
        let entries = list.data.map { model in
            let thinks = [model.capabilities?.thinking?.supported, model.capabilities?.effort?.supported].compactMap { $0 }
            return ModelListEntry(
                id: model.id, displayName: model.display_name, contextWindow: positive(model.max_input_tokens),
                supportsImages: model.capabilities?.image_input?.supported,
                isReasoning: thinks.isEmpty ? nil : thinks.contains(true),
                created: model.created_at.flatMap(rfc3339), family: model.line)
        }
        return AnthropicPage(entries: entries, nextCursor: list.has_more == true ? list.last_id : nil)
    }

    /// OpenAI-format `GET …/models` (OpenAI, DeepSeek, custom servers): `data[].id` only.
    public static func idsOnly(_ data: Data) throws -> [ModelListEntry] {
        try JSONDecoder().decode(IDList.self, from: data).data.map { ModelListEntry(id: $0.id) }
    }

    /// OpenAI's list includes models that can't chat. Hidden by family name.
    static let nonChatFamilies = ["embedding", "tts", "whisper", "transcribe", "dall-e", "gpt-image", "moderation",
                                  "realtime", "audio", "davinci", "babbage", "search", "computer-use"]

    public static func chatModels(_ entries: [ModelListEntry]) -> [ModelListEntry] {
        entries.filter { entry in
            let id = entry.id.lowercased()
            return !nonChatFamilies.contains { id.contains($0) }
        }
    }

    /// OpenRouter `GET /api/v1/models` (https://openrouter.ai/docs/api/api-reference/models/get-models, checked
    /// 2026-12-08): `name`, `context_length`, `pricing.prompt`/`completion`/`input_cache_read`/`input_cache_write`
    /// as USD-per-token strings, `architecture.input_modalities` and `supported_parameters`. Routers price at "-1".
    public static func openRouter(_ data: Data) throws -> [ModelListEntry] {
        try JSONDecoder().decode(OpenRouterList.self, from: data).data.map { model in
            ModelListEntry(
                id: model.id, displayName: model.name, contextWindow: positive(model.context_length),
                supportsImages: model.architecture?.input_modalities.map { $0.contains("image") },
                prices: model.pricing.flatMap(prices),
                isReasoning: model.supported_parameters.map { $0.contains("reasoning") },
                created: model.created.map { Date(timeIntervalSince1970: $0) })
        }
    }

    // MARK: Internals

    private static func prices(_ pricing: OpenRouterList.Pricing) -> ModelPrices? {
        guard let input = perMTok(pricing.prompt), let output = perMTok(pricing.completion) else { return nil }
        return ModelPrices(inputPerMTok: input, outputPerMTok: output,
                           cacheReadPerMTok: perMTok(pricing.input_cache_read), cacheWritePerMTok: perMTok(pricing.input_cache_write))
    }

    /// A USD-per-token string as USD per million tokens. Negative ("-1" on routers), non-finite or unparsable is nil.
    static func perMTok(_ text: String?) -> Double? {
        guard let text, let perToken = Double(text), perToken.isFinite, perToken >= 0 else { return nil }
        let perMillion = perToken * 1_000_000
        return perMillion.isFinite ? perMillion : nil // a huge per-token price overflows once scaled
    }

    private static func positive(_ value: Int?) -> Int? { value.flatMap { $0 > 0 ? $0 : nil } }

    private static func rfc3339(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        if let date = plain.date(from: text) { return date }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text)
    }

    // Wire shapes. Field names follow the JSON.
    private struct Support: Decodable { let supported: Bool? }
    private struct AnthropicList: Decodable {
        struct Capabilities: Decodable { let image_input: Support?; let thinking: Support?; let effort: Support? }
        struct Model: Decodable {
            let id: String; let display_name: String?; let max_input_tokens: Int?
            let created_at: String?; let line: String?; let capabilities: Capabilities?
        }
        let data: [Model]; let has_more: Bool?; let last_id: String?
    }
    private struct IDList: Decodable {
        struct Model: Decodable { let id: String }
        let data: [Model]
    }
    private struct OpenRouterList: Decodable {
        struct Pricing: Decodable {
            let prompt: String?; let completion: String?; let input_cache_read: String?; let input_cache_write: String?
        }
        struct Architecture: Decodable { let input_modalities: [String]? }
        struct Model: Decodable {
            let id: String; let name: String?; let created: Double?; let context_length: Int?
            let architecture: Architecture?; let pricing: Pricing?; let supported_parameters: [String]?
        }
        let data: [Model]
    }
}
