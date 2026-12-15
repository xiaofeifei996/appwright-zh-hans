import Foundation
import Observation

/// Settings → Providers for the providers beyond Anthropic (whose key keeps its own section in `AgentSettingsModel`):
/// each one's key, Check (the model-list fetch) and status, and the custom endpoint's form. Keys pass straight
/// through to their stores; none is held here.
@MainActor @Observable
public final class ProvidersSettingsModel {
    public enum Status: Equatable, Sendable {
        case noKey
        /// A key is stored but no list has been fetched with it.
        case unchecked
        case checking
        case valid(count: Int, fetchedAt: Date)
        case invalid
        case failed(String)
        /// The check failed, but an older list is still cached and the pickers use it.
        case offline(count: Int, fetchedAt: Date, reason: String)
    }

    /// The providers this model manages keys for, in settings order.
    public static let keyedProviders: [ModelProvider] = [.openai, .deepseek, .openrouter]

    public private(set) var custom: CustomEndpointConfig?
    public private(set) var customStatus = Status.noKey
    /// Bumped whenever a key or a list changes, so pickers re-read.
    public private(set) var revision = 0
    private var statuses: [ModelProvider: Status] = [:]
    private var keyErrors: [ModelProvider: String] = [:]

    @ObservationIgnored private let keyStore: (ModelProvider) -> any AgentKeyStoring
    @ObservationIgnored private let lists: any ModelListStoring
    @ObservationIgnored private let customStore: any CustomEndpointStoring
    /// Bumped per provider by every key change and check; a check only reports if it is still the latest.
    @ObservationIgnored private var generations: [ModelProvider: Int] = [:]

    public init(keyStore: @escaping (ModelProvider) -> any AgentKeyStoring, lists: any ModelListStoring,
                customStore: any CustomEndpointStoring) {
        self.keyStore = keyStore
        self.lists = lists
        self.customStore = customStore
        custom = customStore.load()
        for provider in Self.keyedProviders { statuses[provider] = initialStatus(provider) }
        if let custom { customStatus = cachedStatus(custom.listEndpoint) ?? .unchecked }
    }

    public func status(_ provider: ModelProvider) -> Status { statuses[provider] ?? .noKey }
    public func keyError(_ provider: ModelProvider) -> String? { keyErrors[provider] }
    public func hasKey(_ provider: ModelProvider) -> Bool { storedKey(provider) != nil }
    /// The stored key, for showing a masked suffix. Callers must not keep it.
    public func loadKey(for provider: ModelProvider) -> String? { storedKey(provider) }

    /// Validates and stores a pasted key, then checks it. Returns whether it was saved; messages never echo the key.
    @discardableResult
    public func saveKey(_ draft: String, for provider: ModelProvider) async -> Bool {
        let key = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ClaudeRequest.isWellFormed(key) else {
            keyErrors[provider] = AgentSettingsModel.malformedKeyMessage
            return false
        }
        do { try keyStore(provider).saveKey(key) } catch {
            keyErrors[provider] = error.localizedDescription
            return false
        }
        keyErrors[provider] = nil
        statuses[provider] = .unchecked
        revision += 1
        await check(provider)
        return true
    }

    public func deleteKey(for provider: ModelProvider) async {
        do { try keyStore(provider).deleteKey() } catch {
            keyErrors[provider] = error.localizedDescription
            return
        }
        keyErrors[provider] = nil
        bump(provider)
        statuses[provider] = .noKey
        if let endpoint = ProviderEndpoint.builtIn(provider) { await lists.remove(endpoint) }
        revision += 1
    }

    /// Settings → Check: always fetches the list with the stored key.
    public func check(_ provider: ModelProvider) async {
        guard let endpoint = ProviderEndpoint.builtIn(provider), let key = storedKey(provider) else {
            statuses[provider] = .noKey
            return
        }
        let generation = bump(provider)
        statuses[provider] = .checking
        let state = await lists.forceRefresh(endpoint, key: key)
        guard generations[provider] == generation else { return }  // the key changed meanwhile
        statuses[provider] = Self.status(after: state)
        revision += 1
    }

    // MARK: Custom endpoint

    /// Saves a valid draft (and its key, if one was typed). Returns one message per bad field; empty when saved.
    public func saveCustom(_ draft: CustomEndpointDraft) -> [CustomEndpointDraft.Field: String] {
        let key = draft.key.trimmingCharacters(in: .whitespacesAndNewlines)
        var errors: [CustomEndpointDraft.Field: String] = [:]
        if !key.isEmpty, !ClaudeRequest.isWellFormed(key) { errors[.key] = AgentSettingsModel.malformedKeyMessage }
        let config: CustomEndpointConfig
        switch draft.validated() {
        case .success(let valid) where errors.isEmpty: config = valid
        case .success: return errors
        case .failure(let invalid): return invalid.messages.merging(errors) { a, _ in a }
        }
        do {
            if !key.isEmpty {
                try keyStore(.custom).saveKey(key)
            } else if custom != nil, !keepsSavedKey(for: draft) {
                try keyStore(.custom).deleteKey() // the old server's key never goes to a new one
            }
        } catch { return [.key: error.localizedDescription] }
        customStore.save(config)
        custom = config
        customStatus = cachedStatus(config.listEndpoint) ?? .unchecked
        revision += 1
        return [:]
    }

    /// The draft endpoint's model IDs from its `/models`, with the typed key or the stored one; nil when the server
    /// has no list (the form then takes a typed ID).
    public func listCustomModels(_ draft: CustomEndpointDraft) async -> [String]? {
        guard case .success(let url) = EndpointURLValidator.validate(draft.url) else { return nil }
        let typed = draft.key.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = !typed.isEmpty ? typed : keepsSavedKey(for: draft) ? storedKey(.custom) ?? "" : ""
        customStatus = .checking
        let state = await lists.forceRefresh(.custom(baseURL: url, format: draft.format), key: key)
        customStatus = Self.status(after: state)
        guard state.outcome == .fetched else { return nil }
        revision += 1
        return state.entries.map(\.id)
    }

    /// Whether a blank key field means "use the saved key" for this draft: only while it points at the saved
    /// server (same scheme, host and port). Otherwise the saved key would follow the URL to a different server.
    public func keepsSavedKey(for draft: CustomEndpointDraft) -> Bool {
        guard let custom, case .success(let url) = EndpointURLValidator.validate(draft.url) else { return false }
        return Self.origin(url) == Self.origin(custom.baseURL)
    }

    private static func origin(_ url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(url.host?.lowercased() ?? ""):\(port)"
    }

    public func removeCustom() async {
        if let custom { await lists.remove(custom.listEndpoint) }
        try? keyStore(.custom).deleteKey()
        customStore.save(nil)
        custom = nil
        customStatus = .noKey
        revision += 1
    }

    // MARK: Helpers

    private func storedKey(_ provider: ModelProvider) -> String? {
        (try? keyStore(provider).readKey()).flatMap { $0 }.flatMap { $0.isEmpty ? nil : $0 }
    }

    @discardableResult
    private func bump(_ provider: ModelProvider) -> Int {
        let next = (generations[provider] ?? 0) + 1
        generations[provider] = next
        return next
    }

    private func initialStatus(_ provider: ModelProvider) -> Status {
        guard storedKey(provider) != nil else { return .noKey }
        return ProviderEndpoint.builtIn(provider).flatMap(cachedStatus) ?? .unchecked
    }

    private func cachedStatus(_ endpoint: ProviderEndpoint) -> Status? {
        lists.cached(endpoint).map { .valid(count: $0.entries.count, fetchedAt: $0.fetchedAt) }
    }

    private static func status(after state: ModelListState) -> Status {
        switch state.outcome {
        case .fetched, .cached: return .valid(count: state.entries.count, fetchedAt: state.fetchedAt ?? .distantPast)
        case .invalid: return .invalid
        case .failed(let reason):
            guard let fetchedAt = state.fetchedAt, !state.entries.isEmpty else { return .failed(reason) }
            return .offline(count: state.entries.count, fetchedAt: fetchedAt, reason: reason)
        }
    }
}
