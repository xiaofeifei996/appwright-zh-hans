import EditRunKit
import Foundation

/// The app's model lists: fetched with each provider's key over a session that never follows redirects (a redirect
/// must never carry a key to another host), cached in Caches, and resolved into models with the metadata table.
struct ModelLists: Sendable {
    let client: ModelListClient
    let store: ModelListStore
    let custom: CustomEndpointStore

    static func live(caches: URL = .cachesDirectory, custom: CustomEndpointStore = .live) -> ModelLists {
        let client = ModelListClient(transport: LiveBackends.transport)
        return ModelLists(client: client, store: ModelListStore(directory: caches.appendingPathComponent("ModelLists"), client: client),
                          custom: custom)
    }

    /// The model with what its cached list says, then the table, then the defaults. The custom endpoint's own model
    /// takes its settings (window, prices, images) from the endpoint's configuration.
    func resolve(_ provider: ModelProvider, _ id: String) -> AgentModel {
        if provider == .custom, let config = custom.load(), config.modelID == id { return config.model }
        let entry = ProviderEndpoint.builtIn(provider).flatMap { store.cached($0) }?.entries.first { $0.id == id }
        return ModelMetadataTable.resolve(provider: provider, id: id, listEntry: entry)
    }

    /// A provider's cached list as models; the custom endpoint offers its one configured model.
    func models(_ provider: ModelProvider) -> [AgentModel] {
        if provider == .custom { return custom.load().map { [$0.model] } ?? [] }
        guard let endpoint = ProviderEndpoint.builtIn(provider), let list = store.cached(endpoint) else { return [] }
        return list.entries.map { ModelMetadataTable.resolve(provider: provider, id: $0.id, listEntry: $0) }
    }

    /// Refetches a built-in provider's list if it is stale, with its key from the Keychain. The custom endpoint's model
    /// comes from its settings, so it has nothing to refresh.
    func refreshIfStale(_ provider: ModelProvider) async {
        guard let endpoint = ProviderEndpoint.builtIn(provider),
              let key = (try? KeychainKeyStore.provider(provider).readKey()).flatMap({ $0 }) else { return }
        _ = await store.refreshIfStale(endpoint, key: key)
    }

    /// The newest Opus-family model in Anthropic's cached list; nil before it has loaded.
    func defaultAnthropicModelID() -> String? {
        ModelCatalog.defaultModelID(in: store.cached(.anthropic)?.entries ?? [], lastUsed: nil)
    }
}
