import Foundation

/// What the shared key screen needs from a provider's model. Each conformer passes straight through to the existing
/// settings model, so how a key is stored and checked does not change.
@MainActor
public protocol KeyScreenBacking {
    var hasKey: Bool { get }
    /// The masked-key row's status; nil when no key is saved.
    var status: RowStatus? { get }
    /// A line under the masked key, only where it adds to the status: when the list was updated, why it is offline, why a
    /// check failed.
    var detail: String? { get }
    var errorMessage: String? { get }
    /// "••••" plus the key's last characters; nil with no key. Reads the store each call and keeps nothing.
    func maskedKey() -> String?
    /// Validates and stores a pasted key; returns whether it was saved.
    func save(_ draft: String) async -> Bool
    /// Checks the stored key (never a draft). A no-op where the provider has no check.
    func check() async
    func remove() async
}

/// Anthropic's key, held by `AgentSettingsModel`.
@MainActor
public struct AnthropicKeyBacking: KeyScreenBacking {
    private let settings: AgentSettingsModel
    public init(_ settings: AgentSettingsModel) { self.settings = settings }

    public var hasKey: Bool { settings.hasKey }
    public var status: RowStatus? { hasKey ? .anthropic(hasKey: true, testState: settings.testState) : nil }
    public var errorMessage: String? { settings.errorMessage }

    public var detail: String? {
        switch settings.testState {
        case .idle, .testing, .valid, .invalid: nil  // the status already says it
        case .failed(let message): message
        }
    }

    public func maskedKey() -> String? { settings.loadKey().map(KeyScreenRules.mask) }
    public func save(_ draft: String) async -> Bool { settings.saveKey(draft) }
    public func check() async { await settings.testKey(draft: "") }
    public func remove() async { settings.deleteKey() }
}

/// The optional Brave Search key, held by `AgentSettingsModel`. It has no check.
@MainActor
public struct BraveKeyBacking: KeyScreenBacking {
    private let settings: AgentSettingsModel
    public init(_ settings: AgentSettingsModel) { self.settings = settings }

    public var hasKey: Bool { settings.hasSearchKey }
    public var status: RowStatus? { hasKey ? RowStatus(text: "Saved") : nil }
    public var detail: String? { nil }
    public var errorMessage: String? { settings.searchErrorMessage }

    public func maskedKey() -> String? { settings.loadSearchKey().map(KeyScreenRules.mask) }
    public func save(_ draft: String) async -> Bool { settings.saveSearchKey(draft) }
    public func check() async {}
    public func remove() async { settings.deleteSearchKey() }
}

/// OpenAI, DeepSeek or OpenRouter, held by `ProvidersSettingsModel`. Saving checks the key, as it does today.
@MainActor
public struct ProviderKeyBacking: KeyScreenBacking {
    private let providers: ProvidersSettingsModel
    private let provider: ModelProvider
    public init(_ providers: ProvidersSettingsModel, provider: ModelProvider) {
        self.providers = providers; self.provider = provider
    }

    public var hasKey: Bool { providers.hasKey(provider) }
    public var status: RowStatus? { hasKey ? .provider(providers.status(provider)) : nil }
    public var errorMessage: String? { providers.keyError(provider) }

    public var detail: String? {
        switch providers.status(provider) {
        case .noKey, .unchecked, .checking, .invalid: nil  // an invalid key's status already says it
        case .valid(let count, let fetchedAt):
            "Key is valid: \(RowStatus.models(count)), updated \(Self.ago(fetchedAt))"
        case .failed(let message): message
        case .offline(let count, let fetchedAt, let reason):
            "\(reason) Using the \(RowStatus.models(count)) from \(Self.ago(fetchedAt))."
        }
    }

    public func maskedKey() -> String? { providers.loadKey(for: provider).map(KeyScreenRules.mask) }
    public func save(_ draft: String) async -> Bool { await providers.saveKey(draft, for: provider) }
    public func check() async { await providers.check(provider) }
    public func remove() async { await providers.deleteKey(for: provider) }

    private static func ago(_ date: Date) -> String { date.formatted(.relative(presentation: .named)) }
}
