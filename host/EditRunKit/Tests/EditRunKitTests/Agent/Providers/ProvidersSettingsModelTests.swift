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

/// A list store whose next fetch result the test sets; it records what was asked of it.
private actor FakeLists: ModelListStoring {
    nonisolated let cache: Box<[String: (entries: [ModelListEntry], fetchedAt: Date)]>
    var next: ModelListResult = .list([])
    private(set) var fetches: [(endpoint: String, key: String)] = []
    private(set) var removed: [String] = []
    let now: Date

    init(now: Date, cache: [String: (entries: [ModelListEntry], fetchedAt: Date)] = [:]) {
        self.now = now; self.cache = Box(cache)
    }

    func setNext(_ result: ModelListResult) { next = result }

    nonisolated func cached(_ endpoint: ProviderEndpoint) -> (entries: [ModelListEntry], fetchedAt: Date)? { cache.value[endpoint.cacheKey] }

    func refreshIfStale(_ endpoint: ProviderEndpoint, key: String) async -> ModelListState {
        await forceRefresh(endpoint, key: key)
    }

    func forceRefresh(_ endpoint: ProviderEndpoint, key: String) async -> ModelListState {
        fetches.append((endpoint.cacheKey, key))
        let old = cached(endpoint)
        switch next {
        case .list(let entries):
            cache.mutate { $0[endpoint.cacheKey] = (entries, now) }
            return ModelListState(entries: entries, fetchedAt: now, outcome: .fetched)
        case .invalid: return ModelListState(entries: old?.entries ?? [], fetchedAt: old?.fetchedAt, outcome: .invalid)
        case .error(let m): return ModelListState(entries: old?.entries ?? [], fetchedAt: old?.fetchedAt, outcome: .failed(m))
        }
    }

    func remove(_ endpoint: ProviderEndpoint) { removed.append(endpoint.cacheKey); cache.mutate { $0[endpoint.cacheKey] = nil } }
}

private final class CustomStore: CustomEndpointStoring, @unchecked Sendable {
    var config: CustomEndpointConfig?
    init(_ config: CustomEndpointConfig? = nil) { self.config = config }
    func load() -> CustomEndpointConfig? { config }
    func save(_ config: CustomEndpointConfig?) { self.config = config }
}

private let now = Date(timeIntervalSince1970: 1_800_000_000)
private let entries = [ModelListEntry(id: "gpt-5.5"), ModelListEntry(id: "gpt-5.4")]

@MainActor
private func make(keys: [ModelProvider: Keys] = [:], lists: FakeLists = FakeLists(now: now),
                  custom: CustomStore = CustomStore()) -> ProvidersSettingsModel {
    var stores = keys
    for provider in ModelProvider.allCases where stores[provider] == nil { stores[provider] = Keys() }
    return ProvidersSettingsModel(keyStore: { stores[$0]! }, lists: lists, customStore: custom)
}

@MainActor @Suite struct ProvidersSettingsModelTests {
    @Test func statusStartsFromTheKeyAndTheCachedList() {
        let lists = FakeLists(now: now, cache: [ProviderEndpoint.openAI.cacheKey: (entries, now)])
        let m = make(keys: [.openai: Keys("sk-proj-O"), .deepseek: Keys("sk-D")], lists: lists)
        #expect(m.status(.openai) == .valid(count: 2, fetchedAt: now))
        #expect(m.status(.deepseek) == .unchecked)
        #expect(m.status(.openrouter) == .noKey)
    }

    @Test func savingAKeyChecksItAndReportsTheModelCount() async {
        let lists = FakeLists(now: now)
        await lists.setNext(.list(entries))
        let m = make(lists: lists)
        #expect(await m.saveKey(" sk-proj-NEW \n", for: .openai))
        #expect(m.status(.openai) == .valid(count: 2, fetchedAt: now))
        #expect(await lists.fetches.map(\.key) == ["sk-proj-NEW"])
        #expect(m.revision > 0)
    }

    @Test func aMalformedKeyIsRefusedWithoutSavingOrFetching() async {
        let keys = Keys()
        let lists = FakeLists(now: now)
        let m = make(keys: [.openai: keys], lists: lists)
        #expect(!(await m.saveKey("two words", for: .openai)))
        #expect(m.keyError(.openai) == AgentSettingsModel.malformedKeyMessage)
        #expect(keys.key == nil)
        #expect(await lists.fetches.isEmpty)
    }

    @Test func aRejectedKeyIsInvalid() async {
        let lists = FakeLists(now: now)
        await lists.setNext(.invalid)
        let m = make(keys: [.deepseek: Keys("sk-D")], lists: lists)
        await m.check(.deepseek)
        #expect(m.status(.deepseek) == .invalid)
    }

    @Test func aFailedCheckKeepsTheCachedListAsOffline() async {
        let lists = FakeLists(now: now, cache: [ProviderEndpoint.openRouter.cacheKey: (entries, now)])
        await lists.setNext(.error("The Internet connection appears to be offline."))
        let m = make(keys: [.openrouter: Keys("sk-or-R")], lists: lists)
        await m.check(.openrouter)
        #expect(m.status(.openrouter) == .offline(count: 2, fetchedAt: now, reason: "The Internet connection appears to be offline."))
        await lists.setNext(.error("timed out"))
        let bare = make(keys: [.deepseek: Keys("sk-D")], lists: lists)
        await bare.check(.deepseek)
        #expect(bare.status(.deepseek) == .failed("timed out"))
    }

    @Test func removingAKeyDropsItsListAndStatus() async {
        let keys = Keys("sk-proj-O")
        let lists = FakeLists(now: now, cache: [ProviderEndpoint.openAI.cacheKey: (entries, now)])
        let m = make(keys: [.openai: keys], lists: lists)
        await m.deleteKey(for: .openai)
        #expect(keys.key == nil)
        #expect(m.status(.openai) == .noKey)
        #expect(lists.cached(.openAI) == nil)
    }

    @Test func aCheckThatFinishesAfterTheKeyWasRemovedIsIgnored() async {
        let lists = FakeLists(now: now)
        await lists.setNext(.list(entries))
        let m = make(keys: [.openai: Keys("sk-proj-O")], lists: lists)
        let check = Task { await m.check(.openai) }
        await m.deleteKey(for: .openai)
        await check.value
        #expect(m.status(.openai) == .noKey)
    }
}

@MainActor @Suite struct ProvidersCustomEndpointTests {
    private var draft: CustomEndpointDraft {
        CustomEndpointDraft(name: "Mac Studio", url: "http://studio.local:11434/v1", format: .openAIChat, key: "",
                            modelID: "llama3.1:8b", contextWindow: "", inputPrice: "", outputPrice: "", supportsImages: false)
    }

    @Test func aValidDraftIsSavedWithDefaults() {
        let store = CustomStore()
        let m = make(custom: store)
        #expect(m.saveCustom(draft).isEmpty)
        #expect(store.config == CustomEndpointConfig(name: "Mac Studio", baseURL: URL(string: "http://studio.local:11434/v1")!,
                                                     format: .openAIChat, modelID: "llama3.1:8b"))
        #expect(m.custom == store.config)
    }

    @Test func eachBadFieldGetsItsOwnMessageAndNothingIsSaved() {
        var bad = draft
        bad.url = "http://evil.com/v1"
        bad.modelID = " "
        bad.contextWindow = "lots"
        bad.inputPrice = "-1"
        let store = CustomStore()
        let errors = make(custom: store).saveCustom(bad)
        #expect(errors[.url] == EndpointURLValidator.Rejection.insecureRemoteHost.message)
        #expect(errors[.modelID] != nil)
        #expect(errors[.contextWindow] != nil)
        #expect(errors[.inputPrice] != nil)
        #expect(errors[.outputPrice] == nil)
        #expect(store.config == nil)
    }

    @Test func aKeyInTheDraftGoesToTheCustomKeychainItemOnly() {
        let custom = Keys(), openAI = Keys()
        var keyed = draft
        keyed.key = "sk-local"
        _ = make(keys: [.custom: custom, .openai: openAI]).saveCustom(keyed)
        #expect(custom.key == "sk-local")
        #expect(openAI.key == nil)
    }

    @Test func checkingTheEndpointListsItsModelsAndFallsBackToATypedID() async {
        let lists = FakeLists(now: now)
        await lists.setNext(.list([ModelListEntry(id: "llama3.1:8b"), ModelListEntry(id: "qwen3")]))
        let m = make(lists: lists, custom: CustomStore())
        let ids = await m.listCustomModels(draft)
        #expect(ids == ["llama3.1:8b", "qwen3"])
        #expect(await lists.fetches.first?.endpoint == ProviderEndpoint.custom(baseURL: URL(string: "http://studio.local:11434/v1")!,
                                                                               format: .openAIChat).cacheKey)
        await lists.setNext(.error("Could not connect"))
        #expect(await m.listCustomModels(draft) == nil, "the form then takes a typed ID")
    }

    private static let saved = CustomEndpointConfig(name: "Mac Studio", baseURL: URL(string: "http://studio.local:11434/v1")!,
                                                    format: .openAIChat, modelID: "llama3.1:8b")

    @Test(arguments: ["http://other.local:11434/v1", "http://studio.local:8080/v1", "https://studio.local:11434/v1"])
    func theSavedKeyIsNotSentToAnotherServer(url: String) async {
        let lists = FakeLists(now: now)
        let m = make(keys: [.custom: Keys("sk-studio")], lists: lists, custom: CustomStore(Self.saved))
        var moved = draft
        moved.url = url
        #expect(!m.keepsSavedKey(for: moved))
        _ = await m.listCustomModels(moved)
        #expect(await lists.fetches.map(\.key) == [""], "a blank key field sends no key to a new host, port or scheme")
    }

    @Test func theSavedKeyIsSentWhenOnlyThePathChanges() async {
        let lists = FakeLists(now: now)
        let m = make(keys: [.custom: Keys("sk-studio")], lists: lists, custom: CustomStore(Self.saved))
        var same = draft
        same.url = "http://STUDIO.local:11434/api/v1"
        #expect(m.keepsSavedKey(for: same))
        _ = await m.listCustomModels(same)
        #expect(await lists.fetches.map(\.key) == ["sk-studio"])
    }

    @Test func savingANewServerWithABlankKeyClearsTheOldKey() {
        let key = Keys("sk-studio")
        let m = make(keys: [.custom: key], custom: CustomStore(Self.saved))
        var moved = draft
        moved.url = "http://other.local:11434/v1"
        #expect(m.saveCustom(moved).isEmpty)
        #expect(key.key == nil)
    }

    @Test func savingTheSameServerWithABlankKeyKeepsIt() {
        let key = Keys("sk-studio")
        let m = make(keys: [.custom: key], custom: CustomStore(Self.saved))
        var renamed = draft
        renamed.name = "Studio"
        #expect(m.saveCustom(renamed).isEmpty)
        #expect(key.key == "sk-studio")
    }

    @Test func removingTheEndpointDeletesItsKeyToo() async {
        let store = CustomStore(CustomEndpointConfig(name: "x", baseURL: URL(string: "https://a.example/v1")!,
                                                     format: .openAIChat, modelID: "m"))
        let key = Keys("sk-local")
        let m = make(keys: [.custom: key], custom: store)
        await m.removeCustom()
        #expect(store.config == nil && key.key == nil && m.custom == nil)
    }
}
