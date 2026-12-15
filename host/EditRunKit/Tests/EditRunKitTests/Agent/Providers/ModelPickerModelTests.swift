import Testing
import Foundation
@testable import EditRunKit

private func models(_ provider: ModelProvider, _ ids: [String]) -> [AgentModel] {
    ids.map { ModelMetadataTable.resolve(provider: provider, id: $0) }
}

private final class Refreshes: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var providers: [ModelProvider] = []
    func record(_ provider: ModelProvider) { lock.withLock { providers.append(provider) } }
}

@MainActor
private func picker(keys: Set<ModelProvider>, lists: [ModelProvider: [AgentModel]], mode: ModelPickerModel.Mode = .chat,
                    current: AgentModel? = nil, refreshes: Refreshes = Refreshes(),
                    onRefresh: @escaping @Sendable (ModelProvider) -> Void = { _ in }) -> ModelPickerModel {
    ModelPickerModel(mode: mode, hasKey: { keys.contains($0) }, models: { lists[$0] ?? [] },
                     refresh: { provider in refreshes.record(provider); onRefresh(provider) }, current: current)
}

@MainActor @Suite struct ModelPickerModelTests {
    private let all: [ModelProvider: [AgentModel]] = [
        .custom: models(.custom, ["llama3"]),
        .openrouter: models(.openrouter, ["openai/gpt-5.5"]),
        .anthropic: models(.anthropic, ["claude-opus-5-5", "claude-haiku-5-5"]),
        .deepseek: models(.deepseek, ["deepseek-v4-pro"]),
        .openai: models(.openai, ["gpt-5.5"]),
    ]

    @Test func groupsFollowTheProviderOrder() {
        let p = picker(keys: Set(ModelProvider.allCases), lists: all)
        #expect(p.groups.map(\.provider) == [.anthropic, .openai, .deepseek, .openrouter, .custom])
        #expect(p.groups.first?.title == "Anthropic")
        #expect(p.groups.first?.models.map(\.id) == ["claude-opus-5-5", "claude-haiku-5-5"])
    }

    @Test func aProviderWithoutAKeyIsHidden() {
        let p = picker(keys: [.anthropic, .deepseek], lists: all)
        #expect(p.groups.map(\.provider) == [.anthropic, .deepseek])
    }

    @Test func searchAppearsOnlyPastTwelveModelsInAGroup() {
        let twelve = models(.openrouter, (1...12).map { "vendor/model-\($0)" })
        #expect(!picker(keys: [.openrouter], lists: [.openrouter: twelve]).showsSearch)
        let thirteen = twelve + models(.openrouter, ["vendor/model-13"])
        #expect(picker(keys: [.openrouter], lists: [.openrouter: thirteen]).showsSearch)
    }

    @Test func searchMatchesIDsAndNamesIgnoringCase() {
        let p = picker(keys: Set(ModelProvider.allCases), lists: all)
        p.query = "GPT"
        #expect(p.groups.map(\.provider) == [.openai, .openrouter])
        p.query = "opus"
        #expect(p.groups.flatMap(\.models).map(\.id) == ["claude-opus-5-5"], "matched by display name too")
        p.query = "  "
        #expect(p.groups.count == 5)
    }

    @Test func theCurrentModelStaysListedWhenItsListNoLongerHasIt() {
        let gone = ModelMetadataTable.resolve(provider: .openai, id: "gpt-4o")
        let p = picker(keys: [.openai], lists: all, current: gone)
        #expect(p.groups.first?.models.map(\.id) == ["gpt-4o", "gpt-5.5"])
    }

    @Test func openingRefreshesEachKeyedProviderAndPicksUpNewModels() async {
        let lists = Box<[ModelProvider: [AgentModel]]>([.openai: []])
        let refreshes = Refreshes()
        let p = ModelPickerModel(mode: .chat, hasKey: { [.openai, .custom].contains($0) }, models: { lists.value[$0] ?? [] },
                                 refresh: { provider in
                                     refreshes.record(provider)
                                     lists.mutate { $0[.openai] = models(.openai, ["gpt-5.5"]) }
                                 })
        #expect(p.groups.isEmpty)
        await p.refreshStale()
        #expect(refreshes.providers == [.openai, .custom])
        #expect(p.groups.first?.models.map(\.id) == ["gpt-5.5"])
    }

    @Test func theEvalDisablesUnpricedModelsWithAReason() {
        let unpriced = AgentModel(provider: .custom, id: "llama3", displayName: "llama3", contextWindow: 1, prices: nil,
                                  supportsImages: false, isReasoning: false)
        let p = picker(keys: [.custom, .openai], lists: [.custom: [unpriced], .openai: models(.openai, ["gpt-5.5"])], mode: .eval)
        #expect(p.disabledReason(unpriced) == ModelPickerModel.unpricedReason)
        #expect(p.disabledReason(models(.openai, ["gpt-5.5"])[0]) == nil)
        #expect(picker(keys: [.custom], lists: [.custom: [unpriced]]).disabledReason(unpriced) == nil, "chats don't need prices")
    }
}
