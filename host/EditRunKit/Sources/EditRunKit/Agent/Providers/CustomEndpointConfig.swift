import Foundation

/// The one custom endpoint: a user's own server (Ollama, LM Studio, vLLM, LiteLLM, a proxy). Stored in preferences;
/// its key, when it has one, lives in the Keychain like every other key.
public struct CustomEndpointConfig: Codable, Hashable, Sendable {
    public static let defaultContextWindow = ModelMetadataTable.defaultContextWindow

    public var name: String
    /// Already validated by `EndpointURLValidator`. OpenAI format: the versioned base ("…/v1"). Claude format: the host
    /// root, under which the server answers `/v1/messages`.
    public var baseURL: URL
    public var format: WireFormat
    public var modelID: String
    public var contextWindow: Int
    /// Dollars per million tokens. The model is priced only when both are set.
    public var inputPerMTok: Double?
    public var outputPerMTok: Double?
    public var supportsImages: Bool

    public init(name: String, baseURL: URL, format: WireFormat, modelID: String,
                contextWindow: Int = defaultContextWindow, inputPerMTok: Double? = nil, outputPerMTok: Double? = nil,
                supportsImages: Bool = false) {
        self.name = name; self.baseURL = baseURL; self.format = format; self.modelID = modelID
        self.contextWindow = contextWindow; self.inputPerMTok = inputPerMTok; self.outputPerMTok = outputPerMTok
        self.supportsImages = supportsImages
    }

    public var model: AgentModel {
        let prices = inputPerMTok.flatMap { input in outputPerMTok.map { ModelPrices(inputPerMTok: input, outputPerMTok: $0) } }
        return AgentModel(provider: .custom, id: modelID, displayName: modelID, contextWindow: max(contextWindow, 1),
                          prices: prices, supportsImages: supportsImages, isReasoning: false)
    }

    /// Where the server lists its models (and where Check sends the key).
    public var listEndpoint: ProviderEndpoint { .custom(baseURL: baseURL, format: format) }

    /// Whether the stored URL still passes validation: a value edited outside the form is never used.
    public var isValid: Bool { (try? EndpointURLValidator.validate(baseURL.absoluteString).get()) != nil }

    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data() }

    /// nil for unreadable data or a URL that no longer validates.
    public static func decode(_ data: Data) -> CustomEndpointConfig? {
        guard let config = try? JSONDecoder().decode(CustomEndpointConfig.self, from: data), config.isValid else { return nil }
        return config
    }
}
