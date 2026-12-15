import EditRunKit
import Foundation

/// Wiring for `AgentSettingsModel`: where the key and model choice live, and what tests a key.
enum AgentSettings {
    /// Production: keys in the Keychain, model ID, provider and custom endpoint in UserDefaults, Test fetches the
    /// model list.
    @MainActor
    static func live(defaults: UserDefaults = .standard) -> AgentSettingsModel {
        let custom = CustomEndpointStore(defaults: defaults)
        let lists = ModelLists.live(custom: custom)
        return AgentSettingsModel(keyStore: KeychainKeyStore.anthropic, preferences: DefaultsPreferences(defaults: defaults),
                                  // Through the store, so a passing check also caches the list the new-chat default comes from.
                                  makeChecker: { key in StoreKeyChecker(lists: lists.store, endpoint: .anthropic, key: key) },
                                  searchKeyStore: KeychainKeyStore.braveSearch,
                                  resolveModel: { lists.resolve($0, $1) },
                                  defaultModelID: { lists.defaultAnthropicModelID() },
                                  providerKeyStore: { KeychainKeyStore.provider($0) },
                                  customEndpoint: { custom.load() },
                                  models: { lists.models($0) },
                                  refreshList: { await lists.refreshIfStale($0) },
                                  providers: ProvidersSettingsModel(keyStore: { KeychainKeyStore.provider($0) },
                                                                    lists: lists.store, customStore: custom))
    }

    /// Screenshot scenes: an in-memory store (never the Keychain), and Test never touches the network.
    @MainActor
    static func demo(key: String?, model: AgentModel? = nil, searchKey: String? = nil,
                     providerKeys: [ModelProvider: String] = [:], models: [ModelProvider: [AgentModel]] = [:],
                     custom: CustomEndpointConfig? = nil, providers: ProvidersSettingsModel? = nil) -> AgentSettingsModel {
        let stores = providerKeys.mapValues { MemoryKeyStore(key: $0) }
        let settings = AgentSettingsModel(keyStore: MemoryKeyStore(key: key), preferences: MemoryPreferences(),
                                          makeChecker: { _ in DemoKeyChecker() },
                                          searchKeyStore: MemoryKeyStore(key: searchKey),
                                          // Like live settings before a pick, with Opus standing in for the
                                          // newest Opus-family model in a fetched list.
                                          defaultModelID: { DemoModelID.opus },
                                          providerKeyStore: { stores[$0] }, customEndpoint: { custom },
                                          models: { models[$0] ?? [] },
                                          providers: providers)
        if let model { settings.select(model) }
        return settings
    }
}

/// Only the model ID and its provider are stored here, never a key.
struct DefaultsPreferences: AgentPreferenceStoring {
    static let modelKey = "agentModelID"
    static let providerKey = "agentModelProvider"
    let defaults: UserDefaults
    func storedModelID() -> String? { defaults.string(forKey: Self.modelKey) }
    func storeModelID(_ id: String) { defaults.set(id, forKey: Self.modelKey) }
    func storedProviderID() -> String? { defaults.string(forKey: Self.providerKey) }
    func storeProviderID(_ id: String) { defaults.set(id, forKey: Self.providerKey) }
}

private final class MemoryPreferences: AgentPreferenceStoring {
    private var id: String?
    private var provider: String?
    func storedModelID() -> String? { id }
    func storeModelID(_ id: String) { self.id = id }
    func storedProviderID() -> String? { provider }
    func storeProviderID(_ id: String) { provider = id }
}

final class MemoryKeyStore: AgentKeyStoring {
    private var key: String?
    init(key: String?) { self.key = key }
    func readKey() throws -> String? { key }
    func saveKey(_ key: String) throws { self.key = key }
    func deleteKey() throws { key = nil }
}

private struct DemoKeyChecker: KeyChecking {
    func checkKey() async -> KeyCheck { .valid }
}
