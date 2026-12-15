import Testing
import Foundation
@testable import EditRunKit

private final class Keys: AgentKeyStoring, @unchecked Sendable {
    var key: String?
    init(_ key: String? = nil) { self.key = key }
    func readKey() throws -> String? { key }
    func saveKey(_ key: String) throws { self.key = key }
    func deleteKey() throws { key = nil }
}

private final class Prefs: AgentPreferenceStoring {
    var id: String?, provider: String?
    func storedModelID() -> String? { id }
    func storeModelID(_ id: String) { self.id = id }
    func storedProviderID() -> String? { provider }
    func storeProviderID(_ id: String) { provider = id }
}

private struct AlwaysValid: KeyChecking { func checkKey() async -> KeyCheck { .valid } }

private actor NoLists: ModelListStoring {
    nonisolated func cached(_ endpoint: ProviderEndpoint) -> (entries: [ModelListEntry], fetchedAt: Date)? { nil }
    func refreshIfStale(_ endpoint: ProviderEndpoint, key: String) async -> ModelListState { await forceRefresh(endpoint, key: key) }
    func forceRefresh(_ endpoint: ProviderEndpoint, key: String) async -> ModelListState {
        ModelListState(entries: [], fetchedAt: nil, outcome: .fetched)
    }
    func remove(_ endpoint: ProviderEndpoint) {}
}

private final class Custom: CustomEndpointStoring, @unchecked Sendable {
    var config: CustomEndpointConfig?
    init(_ config: CustomEndpointConfig? = nil) { self.config = config }
    func load() -> CustomEndpointConfig? { config }
    func save(_ config: CustomEndpointConfig?) { self.config = config }
}

private let server = CustomEndpointConfig(name: "Mac", baseURL: URL(string: "http://studio.local:11434/v1")!,
                                          format: .openAIChat, modelID: "qwen3-coder:30b")

/// Settings wired the way the app wires them: one key store per provider, shared by both models.
@MainActor
private func make(anthropic: String? = nil, keys: [ModelProvider: String] = [:], search: String? = nil,
                  custom: CustomEndpointConfig? = nil) -> AgentSettingsModel {
    var stores: [ModelProvider: Keys] = [:]
    for provider in ModelProvider.allCases where provider != .anthropic { stores[provider] = Keys(keys[provider]) }
    let customStore = Custom(custom)
    let providers = ProvidersSettingsModel(keyStore: { stores[$0]! }, lists: NoLists(), customStore: customStore)
    return AgentSettingsModel(keyStore: Keys(anthropic), preferences: Prefs(), makeChecker: { _ in AlwaysValid() },
                              searchKeyStore: Keys(search), providerKeyStore: { stores[$0] },
                              customEndpoint: { customStore.load() }, providers: providers)
}

@MainActor @Suite struct AgentKeyAvailabilityTests {
    @Test func aFreshInstallHasNoAgentKey() {
        let settings = make()
        #expect(!settings.hasAnyAgentKey)
        #expect(!settings.canRunAgent)
    }

    @Test func aBraveSearchKeyAloneIsNotAnAgentKey() {
        #expect(!make(search: "BSA-1234567890").hasAnyAgentKey)
    }

    @Test func anyProvidersKeyOrACustomServerCounts() {
        #expect(make(anthropic: "sk-ant-1").hasAnyAgentKey)
        #expect(make(keys: [.openai: "sk-proj-1"]).hasAnyAgentKey)
        #expect(make(keys: [.openrouter: "sk-or-1"]).hasAnyAgentKey)
        #expect(make(custom: server).hasAnyAgentKey)
    }

    @Test func savingAKeyTurnsItOn() async {
        let settings = make()
        #expect(await settings.providers!.saveKey("sk-proj-1234", for: .deepseek))
        #expect(settings.hasAnyAgentKey)
    }

    @Test func theAgentRunsWhenTheChosenModelsProviderHasAKey() {
        #expect(make(anthropic: "sk-ant-1").canRunAgent)
        let openAIOnly = make(keys: [.openai: "sk-proj-1"])
        // The model still defaults to Anthropic's, which has no key: a model from OpenAI has to be chosen first.
        #expect(!openAIOnly.canRunAgent)
        #expect(openAIOnly.needsModelChoice)
        openAIOnly.select(openAIOnly.resolve(.openai, "gpt-5.5"))
        #expect(openAIOnly.canRunAgent)
        #expect(!openAIOnly.needsModelChoice)
    }

    @Test func noKeyAtAllIsNotAModelProblem() {
        #expect(!make().needsModelChoice)
    }

    // MARK: The "Add an API key" sheet for a chat pinned to a provider

    /// A chat pinned to OpenAI with no OpenAI key, while Settings' model has its key: the sheet mustn't say Done
    /// (sending would just open it again), and a Settings model can't help this chat.
    @Test func aChatPinnedToAProviderWithoutAKeyAsksForThatProvidersKey() {
        let state = AgentKeySetupState(settings: make(anthropic: "sk-ant-1"), chatProvider: .openai)
        #expect(state.action == .notNow)
        #expect(!state.showsModelChoice)
        #expect(state.message == "This chat uses OpenAI. Add an OpenAI key, or start a new chat with another model.")
    }

    @Test func savingThePinnedProvidersKeyFinishesTheSheet() async {
        let settings = make(anthropic: "sk-ant-1")
        #expect(await settings.providers!.saveKey("sk-proj-1234", for: .openai))
        #expect(AgentKeySetupState(settings: settings, chatProvider: .openai).action == .done)
    }

    @Test func thePinnedMessageNamesEachProvider() {
        let settings = make()
        #expect(AgentKeySetupState(settings: settings, chatProvider: .deepseek).message
                == "This chat uses DeepSeek. Add a DeepSeek key, or start a new chat with another model.")
        #expect(AgentKeySetupState(settings: settings, chatProvider: .custom).message
                == "This chat uses a custom server. Set one up, or start a new chat with another model.")
    }

    @Test func withoutAChatProviderTheSheetFollowsSettings() {
        let state = AgentKeySetupState(settings: make(keys: [.openai: "sk-proj-1"]))
        #expect(state.message == AgentKeySetupCopy.message)
        #expect(state.showsModelChoice)
        #expect(state.action == .done)
    }
}
