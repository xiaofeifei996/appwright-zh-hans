import Foundation
import Observation

/// Where the API key lives. The host backs this with the Keychain; nothing else may persist the key.
public protocol AgentKeyStoring {
    func readKey() throws -> String?
    func saveKey(_ key: String) throws
    func deleteKey() throws
}

/// Non-secret settings: the picked model's ID and provider.
public protocol AgentPreferenceStoring {
    func storedModelID() -> String?
    func storeModelID(_ id: String)
    /// Nil when only an ID was stored (before providers existed): that model is Anthropic's.
    func storedProviderID() -> String?
    func storeProviderID(_ id: String)
}

public enum KeyCheck: Equatable, Sendable {
    case valid
    case invalid
    case error(String)
}

/// Checks a key against the API. `StoreKeyChecker` is the real one: the key check is the model-list fetch, cached.
public protocol KeyChecking: Sendable {
    func checkKey() async -> KeyCheck
}

/// State and rules behind the Settings screen: save, test and delete the key, pick the model, and keep the optional
/// Brave Search key.
/// The key itself is never held here: it passes through to the store, and drafts live in the view.
@MainActor @Observable
public final class AgentSettingsModel {
    public enum TestState: Equatable, Sendable {
        case idle
        case testing
        case valid
        case invalid
        case failed(String)
    }

    public static let noKeyMessage = "Enter a key first."
    public static let malformedKeyMessage = "That doesn't look like an API key. Paste it without spaces or line breaks."

    public static let malformedSearchKeyMessage = "That doesn't look like a Brave Search key. Paste it without spaces or line breaks."

    public private(set) var hasKey = false
    /// Whether a Brave Search key is stored. The key unlocks `web_search`; without one the agent can still read pages.
    public private(set) var hasSearchKey = false
    public private(set) var searchErrorMessage: String?
    /// The picked model's provider and ID; nil until one is picked.
    public private(set) var selection: (provider: ModelProvider, id: String)?
    public private(set) var testState = TestState.idle
    public private(set) var errorMessage: String?

    @ObservationIgnored private let keyStore: any AgentKeyStoring
    @ObservationIgnored private let searchKeyStore: (any AgentKeyStoring)?
    @ObservationIgnored private let preferences: any AgentPreferenceStoring
    /// Every other provider's key store (Anthropic's is `keyStore`), and the custom endpoint if one is configured.
    @ObservationIgnored private let providerKeyStore: (ModelProvider) -> (any AgentKeyStoring)?
    @ObservationIgnored private let customEndpoint: () -> CustomEndpointConfig?
    @ObservationIgnored private let makeChecker: (String) -> any KeyChecking
    @ObservationIgnored private let resolveModel: (ModelProvider, String) -> AgentModel
    @ObservationIgnored private let defaultModelID: () -> String?
    /// A provider's models as the pickers offer them (its cached list; the custom endpoint's one model).
    @ObservationIgnored private let models: (ModelProvider) -> [AgentModel]
    /// Refetches a provider's list if it is stale.
    @ObservationIgnored private let refreshList: @Sendable (ModelProvider) async -> Void
    /// Settings → Providers; nil where only Anthropic is offered (screenshot scenes, tests).
    @ObservationIgnored public let providers: ProvidersSettingsModel?
    /// Bumped by every new test and every key change; a check only reports if it is still the latest.
    @ObservationIgnored private var checkGeneration = 0

    public init(keyStore: any AgentKeyStoring, preferences: any AgentPreferenceStoring,
                makeChecker: @escaping (String) -> any KeyChecking,
                searchKeyStore: (any AgentKeyStoring)? = nil,
                resolveModel: @escaping (ModelProvider, String) -> AgentModel = { ModelMetadataTable.resolve(provider: $0, id: $1) },
                defaultModelID: @escaping () -> String? = { nil },
                providerKeyStore: @escaping (ModelProvider) -> (any AgentKeyStoring)? = { _ in nil },
                customEndpoint: @escaping () -> CustomEndpointConfig? = { nil },
                models: @escaping (ModelProvider) -> [AgentModel] = { _ in [] },
                refreshList: @escaping @Sendable (ModelProvider) async -> Void = { _ in },
                providers: ProvidersSettingsModel? = nil) {
        self.models = models
        self.refreshList = refreshList
        self.providers = providers
        self.providerKeyStore = providerKeyStore
        self.customEndpoint = customEndpoint
        self.searchKeyStore = searchKeyStore
        self.keyStore = keyStore
        self.preferences = preferences
        self.makeChecker = makeChecker
        self.resolveModel = resolveModel
        self.defaultModelID = defaultModelID
        if let id = preferences.storedModelID() {
            selection = (preferences.storedProviderID().flatMap(ModelProvider.init(rawValue:)) ?? .anthropic, id)
        }
        refreshHasKey()
        hasSearchKey = (try? searchKeyStore?.readKey()) .flatMap { $0 } != nil
    }

    /// The model a new chat starts on: the picked one, else the catalog's default (the newest Opus-family model in
    /// Anthropic's cached list), else the newest Opus this build knows, so an upgrade with no list yet still works.
    public var model: AgentModel? {
        if let selection { return resolveModel(selection.provider, selection.id) }
        return resolveModel(.anthropic, defaultModelID() ?? ModelMetadataTable.newestOpusID)
    }

    /// A grouped picker over every usable provider (a key, or the configured custom endpoint), opening on the
    /// current model.
    public func picker(_ mode: ModelPickerModel.Mode, current: AgentModel? = nil) -> ModelPickerModel {
        ModelPickerModel(mode: mode, hasKey: { [weak self] in self?.loadKey(for: $0) != nil }, models: models,
                         refresh: refreshList, current: current ?? model)
    }

    public func select(_ newModel: AgentModel) {
        selection = (newModel.provider, newModel.id)
        preferences.storeModelID(newModel.id)
        preferences.storeProviderID(newModel.provider.rawValue)
    }

    /// Validates and stores a pasted key. Returns whether it was saved; the message never echoes the input.
    @discardableResult
    public func saveKey(_ draft: String) -> Bool {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ClaudeRequest.isWellFormed(key) else {
            errorMessage = Self.malformedKeyMessage
            return false
        }
        do {
            try keyStore.saveKey(key)
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        errorMessage = nil
        checkGeneration += 1
        testState = .idle
        hasKey = true
        return true
    }

    public func deleteKey() {
        do {
            try keyStore.deleteKey()
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        errorMessage = nil
        checkGeneration += 1
        testState = .idle
        hasKey = false
    }

    /// Validates and stores a pasted Brave Search key. Returns whether it was saved; the message never echoes the input.
    @discardableResult
    public func saveSearchKey(_ draft: String) -> Bool {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, BraveSearchClient.isWellFormed(key) else {
            searchErrorMessage = Self.malformedSearchKeyMessage
            return false
        }
        do {
            try searchKeyStore?.saveKey(key)
        } catch {
            searchErrorMessage = error.localizedDescription
            return false
        }
        searchErrorMessage = nil
        hasSearchKey = searchKeyStore != nil
        return true
    }

    public func deleteSearchKey() {
        do {
            try searchKeyStore?.deleteKey()
        } catch {
            searchErrorMessage = error.localizedDescription
            return
        }
        searchErrorMessage = nil
        hasSearchKey = false
    }

    /// The stored Brave Search key. Nil when there is none or the store can't be read.
    public func loadSearchKey() -> String? { (try? searchKeyStore?.readKey()).flatMap { $0 } }

    /// The stored key, for starting a run. Nil when there is none or the store can't be read.
    public func loadKey() -> String? { try? keyStore.readKey() }

    /// The key for a provider's requests; nil when the provider can't be used. A configured custom endpoint is usable
    /// without one (local servers often need none): its key is then empty.
    public func loadKey(for provider: ModelProvider) -> String? {
        switch provider {
        case .anthropic: return loadKey()
        case .custom:
            guard customEndpoint() != nil else { return nil }
            return (try? providerKeyStore(.custom)?.readKey()).flatMap { $0 } ?? ""
        default: return (try? providerKeyStore(provider)?.readKey()).flatMap { $0 }
        }
    }

    /// The custom endpoint, if one is configured.
    public var customEndpointConfig: CustomEndpointConfig? { customEndpoint() }

    /// A provider's model by ID, with what its cached list and the metadata table know.
    public func resolve(_ provider: ModelProvider, _ id: String) -> AgentModel { resolveModel(provider, id) }

    /// Tests the draft if there is one, otherwise the stored key, against `GET /v1/models`.
    public func testKey(draft: String) async {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let key = trimmed.isEmpty ? loadKey() : trimmed else {
            testState = .failed(Self.noKeyMessage)
            return
        }
        checkGeneration += 1
        let generation = checkGeneration
        testState = .testing
        let result = await makeChecker(key).checkKey()
        guard generation == checkGeneration else { return } // the key changed or a newer test started meanwhile
        switch result {
        case .valid: testState = .valid
        case .invalid: testState = .invalid
        case .error(let message): testState = .failed(message)
        }
    }

    private func refreshHasKey() {
        do {
            hasKey = try keyStore.readKey() != nil
        } catch {
            hasKey = false
            errorMessage = error.localizedDescription
        }
    }
}
