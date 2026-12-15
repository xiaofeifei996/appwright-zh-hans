import Foundation

/// A provider's model list as the app knows it: the cached or just-fetched entries, and how the last fetch went.
public struct ModelListState: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// The cache was fresh enough; nothing was fetched.
        case cached
        case fetched
        /// The key was rejected; `entries` is the old cache, if any.
        case invalid
        /// The fetch failed (offline, server error); `entries` is the old cache, if any.
        case failed(String)
    }

    public var entries: [ModelListEntry]
    /// When `entries` were fetched; nil when there is no cached list.
    public var fetchedAt: Date?
    public var outcome: Outcome

    public init(entries: [ModelListEntry], fetchedAt: Date?, outcome: Outcome) {
        self.entries = entries; self.fetchedAt = fetchedAt; self.outcome = outcome
    }
}

/// Model lists cached on disk, one file per endpoint. Unlike `FileTTLCache`, an old list is kept and served when a
/// refresh fails, so the pickers work offline.
public actor ModelListStore {
    /// A list older than this is refetched when a picker opens.
    public static let maxAge: TimeInterval = 24 * 60 * 60

    private struct Stored: Codable { let key: String; let fetchedAt: Date; let entries: [ModelListEntry] }

    private nonisolated let directory: URL
    private let client: ModelListClient
    private let clock: @Sendable () -> Date

    public init(directory: URL, client: ModelListClient, clock: @escaping @Sendable () -> Date = Date.init) {
        self.directory = directory; self.client = client; self.clock = clock
    }

    /// The cached list, whatever its age. Nonisolated: it only reads the file, so pickers can resolve models synchronously.
    public nonisolated func cached(_ endpoint: ProviderEndpoint) -> (entries: [ModelListEntry], fetchedAt: Date)? {
        guard let data = try? Data(contentsOf: file(for: endpoint)),
              let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.key == endpoint.cacheKey
        else { return nil }
        return (stored.entries, stored.fetchedAt)
    }

    /// Refetches only when the cached list is missing or more than `maxAge` old.
    public func refreshIfStale(_ endpoint: ProviderEndpoint, key: String) async -> ModelListState {
        if let cache = cached(endpoint), clock().timeIntervalSince(cache.fetchedAt) <= Self.maxAge {
            return ModelListState(entries: cache.entries, fetchedAt: cache.fetchedAt, outcome: .cached)
        }
        return await forceRefresh(endpoint, key: key)
    }

    /// Settings → Check: always fetches. A failure keeps the old list.
    public func forceRefresh(_ endpoint: ProviderEndpoint, key: String) async -> ModelListState {
        let result = await client.fetch(endpoint, key: key)
        let cache = cached(endpoint)
        switch result {
        case .list(let entries):
            let now = clock()
            save(Stored(key: endpoint.cacheKey, fetchedAt: now, entries: entries), for: endpoint)
            return ModelListState(entries: entries, fetchedAt: now, outcome: .fetched)
        case .invalid:
            return ModelListState(entries: cache?.entries ?? [], fetchedAt: cache?.fetchedAt, outcome: .invalid)
        case .error(let message):
            return ModelListState(entries: cache?.entries ?? [], fetchedAt: cache?.fetchedAt, outcome: .failed(message))
        }
    }

    /// Drops an endpoint's list (its key was removed).
    public func remove(_ endpoint: ProviderEndpoint) {
        try? FileManager.default.removeItem(at: file(for: endpoint))
    }

    private func save(_ stored: Stored, for endpoint: ProviderEndpoint) {
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: file(for: endpoint), options: .atomic)
    }

    private nonisolated func file(for endpoint: ProviderEndpoint) -> URL {
        directory.appendingPathComponent(FileTTLCache<String>.fileName(for: endpoint.cacheKey))
    }
}

/// What settings and pickers need from the model-list cache; `ModelListStore` is the real one.
public protocol ModelListStoring: Sendable {
    nonisolated func cached(_ endpoint: ProviderEndpoint) -> (entries: [ModelListEntry], fetchedAt: Date)?
    func refreshIfStale(_ endpoint: ProviderEndpoint, key: String) async -> ModelListState
    func forceRefresh(_ endpoint: ProviderEndpoint, key: String) async -> ModelListState
    func remove(_ endpoint: ProviderEndpoint) async
}

extension ModelListStore: ModelListStoring {}
