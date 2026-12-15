import Foundation

/// Where the custom endpoint's settings are kept (never its key).
public protocol CustomEndpointStoring: Sendable {
    func load() -> CustomEndpointConfig?
    func save(_ config: CustomEndpointConfig?)
}

/// The custom endpoint form as typed. `validated()` turns it into a config, or one message per bad field.
public struct CustomEndpointDraft: Hashable, Sendable {
    public enum Field: Hashable, Sendable { case name, url, key, modelID, contextWindow, inputPrice, outputPrice }

    public var name: String
    public var url: String
    public var format: WireFormat
    /// Blank leaves a stored key as it is.
    public var key: String
    public var modelID: String
    /// Blank means the default (128k).
    public var contextWindow: String
    /// Dollars per million tokens; blank means unpriced.
    public var inputPrice: String
    public var outputPrice: String
    public var supportsImages: Bool

    public init(name: String = "", url: String = "", format: WireFormat = .openAIChat, key: String = "", modelID: String = "",
                contextWindow: String = "", inputPrice: String = "", outputPrice: String = "", supportsImages: Bool = false) {
        self.name = name; self.url = url; self.format = format; self.key = key; self.modelID = modelID
        self.contextWindow = contextWindow; self.inputPrice = inputPrice; self.outputPrice = outputPrice
        self.supportsImages = supportsImages
    }

    /// The form for an existing endpoint (its key stays in the Keychain, so the field starts blank).
    public init(_ config: CustomEndpointConfig) {
        self.init(name: config.name, url: config.baseURL.absoluteString, format: config.format, modelID: config.modelID,
                  contextWindow: config.contextWindow == CustomEndpointConfig.defaultContextWindow ? "" : String(config.contextWindow),
                  inputPrice: config.inputPerMTok.map { String($0) } ?? "", outputPrice: config.outputPerMTok.map { String($0) } ?? "",
                  supportsImages: config.supportsImages)
    }

    public static let modelIDMessage = "Pick or type the model's ID."
    public static let contextWindowMessage = "Enter a whole number of tokens, like 128000."
    public static let priceMessage = "Enter dollars per million tokens, like 0.50, or leave it blank."

    public func validated() -> Result<CustomEndpointConfig, Errors> {
        var errors: [Field: String] = [:]
        let validURL = try? EndpointURLValidator.validate(url).get()
        if case .failure(let rejection) = EndpointURLValidator.validate(url) { errors[.url] = rejection.message }
        let model = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.isEmpty { errors[.modelID] = Self.modelIDMessage }
        let window = Self.window(contextWindow)
        if window == nil { errors[.contextWindow] = Self.contextWindowMessage }
        let input = Self.price(inputPrice), output = Self.price(outputPrice)
        if input == nil { errors[.inputPrice] = Self.priceMessage }
        if output == nil { errors[.outputPrice] = Self.priceMessage }
        guard errors.isEmpty, let validURL, let window, let input, let output else { return .failure(Errors(messages: errors)) }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return .success(CustomEndpointConfig(name: trimmedName.isEmpty ? ModelProvider.custom.displayName : trimmedName,
                                             baseURL: validURL, format: format, modelID: model, contextWindow: window,
                                             inputPerMTok: input, outputPerMTok: output, supportsImages: supportsImages))
    }

    public struct Errors: Error, Equatable, Sendable {
        public let messages: [Field: String]
    }

    /// The default for blank; nil for anything but a positive whole number.
    private static func window(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return CustomEndpointConfig.defaultContextWindow }
        return Int(trimmed).flatMap { $0 > 0 ? $0 : nil }
    }

    /// `.some(nil)` for blank (unpriced); nil for anything but a finite, non-negative number.
    private static func price(_ text: String) -> Double?? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .some(nil) }
        guard let value = Double(trimmed), value.isFinite, value >= 0 else { return nil }
        return .some(value)
    }
}
