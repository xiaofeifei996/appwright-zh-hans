import Foundation

extension AgentSettingsModel {
    /// Whether any provider can serve the agent: a saved key, or a configured custom server (which may need none).
    /// A Brave Search key doesn't count. Reads observed state only, so views update when a key is saved or removed.
    public var hasAnyAgentKey: Bool { hasKey || providers?.hasAnyKey == true }

    /// Whether the agent can start a request now: the chosen model's provider has a key. The same test a chat makes
    /// before it sends.
    public var canRunAgent: Bool { model.flatMap { loadKey(for: $0.provider) } != nil }

    /// A key is saved, but not for the chosen model's provider, so a model has to be picked before the agent can run.
    public var needsModelChoice: Bool { hasAnyAgentKey && !canRunAgent }
}

extension ProvidersSettingsModel {
    /// A key for any built-in provider here, or a configured custom server.
    public var hasAnyKey: Bool { custom != nil || Self.keyedProviders.contains { status($0) != .noKey } }
}
