import Foundation

/// What the agent step (and the "Add an API key" sheet) shows. A chat pinned to a provider needs that provider's key:
/// a key or a Settings model for another provider can't help it, so the sheet only finishes once that key is saved.
@MainActor
public struct AgentKeySetupState: Equatable {
    public let message: String
    /// The Model row: a key is saved, but not for the Settings model's provider. Never for a pinned chat.
    public let showsModelChoice: Bool
    public let action: WelcomeFlow.AgentStepAction

    public init(settings: AgentSettingsModel, chatProvider: ModelProvider? = nil) {
        guard let chatProvider else {
            message = AgentKeySetupCopy.message
            showsModelChoice = settings.needsModelChoice
            action = WelcomeFlow.AgentStepAction(hasAgentKey: settings.hasAnyAgentKey)
            return
        }
        message = AgentKeySetupCopy.pinnedMessage(chatProvider)
        showsModelChoice = false
        action = WelcomeFlow.AgentStepAction(hasAgentKey: settings.hasStoredKey(for: chatProvider))
    }
}

extension AgentKeySetupCopy {
    /// "This chat uses OpenAI. Add an OpenAI key, or start a new chat with another model."
    public static func pinnedMessage(_ provider: ModelProvider) -> String {
        let ending = "or start a new chat with another model."
        guard provider != .custom else { return "This chat uses a custom server. Set one up, \(ending)" }
        let name = provider.displayName
        let article = "AEIOU".contains(name.prefix(1)) ? "an" : "a"
        return "This chat uses \(name). Add \(article) \(name) key, \(ending)"
    }
}

extension AgentSettingsModel {
    /// Whether `provider` can be used, from observed state only, so a view updates the moment its key is saved.
    public func hasStoredKey(for provider: ModelProvider) -> Bool {
        switch provider {
        case .anthropic: return hasKey
        case .custom: return providers.map { $0.custom != nil } ?? (customEndpointConfig != nil)
        default: return providers.map { $0.status(provider) != .noKey } ?? (loadKey(for: provider) != nil)
        }
    }
}
