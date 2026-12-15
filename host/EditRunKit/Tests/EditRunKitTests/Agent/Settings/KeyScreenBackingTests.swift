import Testing
import Foundation
@testable import EditRunKit

private final class MemoryKeys: AgentKeyStoring, @unchecked Sendable {
    var key: String?
    init(_ key: String? = nil) { self.key = key }
    func readKey() throws -> String? { key }
    func saveKey(_ key: String) throws { self.key = key }
    func deleteKey() throws { key = nil }
}

private final class NoPreferences: AgentPreferenceStoring {
    func storedModelID() -> String? { nil }
    func storeModelID(_ id: String) {}
    func storedProviderID() -> String? { nil }
    func storeProviderID(_ id: String) {}
}

/// Records the key each check was made with.
private final class Checkers: @unchecked Sendable {
    private(set) var checkedKeys: [String] = []
    var result: KeyCheck = .valid
    func make(_ key: String) -> any KeyChecking {
        checkedKeys.append(key)
        return Fixed(result)
    }
    struct Fixed: KeyChecking { let result: KeyCheck; init(_ r: KeyCheck) { result = r }; func checkKey() async -> KeyCheck { result } }
}

private actor EmptyLists: ModelListStoring {
    nonisolated func cached(_ endpoint: ProviderEndpoint) -> (entries: [ModelListEntry], fetchedAt: Date)? { nil }
    func refreshIfStale(_ endpoint: ProviderEndpoint, key: String) async -> ModelListState { await forceRefresh(endpoint, key: key) }
    func forceRefresh(_ endpoint: ProviderEndpoint, key: String) async -> ModelListState {
        ModelListState(entries: [ModelListEntry(id: "a")], fetchedAt: Date(timeIntervalSince1970: 1_800_000_000), outcome: .fetched)
    }
    func remove(_ endpoint: ProviderEndpoint) {}
}

private struct NoCustom: CustomEndpointStoring {
    func load() -> CustomEndpointConfig? { nil }
    func save(_ config: CustomEndpointConfig?) {}
}

@MainActor
private func settings(anthropic: MemoryKeys = MemoryKeys(), search: MemoryKeys = MemoryKeys(),
                      checkers: Checkers = Checkers()) -> AgentSettingsModel {
    AgentSettingsModel(keyStore: anthropic, preferences: NoPreferences(), makeChecker: checkers.make, searchKeyStore: search)
}

@MainActor
private func providers(_ keys: [ModelProvider: MemoryKeys] = [:]) -> ProvidersSettingsModel {
    var stores = keys
    for provider in ModelProvider.allCases where stores[provider] == nil { stores[provider] = MemoryKeys() }
    return ProvidersSettingsModel(keyStore: { stores[$0]! }, lists: EmptyLists(), customStore: NoCustom())
}

private let longKey = "sk-ant-api03-abcdWXYZ"

@MainActor @Suite struct KeyScreenBackingTests {
    @Test func theMaskIsNilWithoutAKeyAndHidesAllButTheEndAfterASave() async {
        let backing = AnthropicKeyBacking(settings())
        #expect(backing.maskedKey() == nil)
        #expect(await backing.save(longKey))
        #expect(backing.hasKey)
        #expect(backing.maskedKey() == "••••WXYZ")
    }

    @Test func removeClearsTheKey() async {
        let backing = BraveKeyBacking(settings(search: MemoryKeys("BSA-key-1234567890")))
        #expect(backing.hasKey)
        await backing.remove()
        #expect(!backing.hasKey)
        #expect(backing.maskedKey() == nil)
    }

    @Test func providerRemoveClearsTheKey() async {
        let model = providers([.openai: MemoryKeys("sk-proj-0123456789")])
        let backing = ProviderKeyBacking(model, provider: .openai)
        #expect(backing.hasKey)
        await backing.remove()
        #expect(!backing.hasKey)
    }

    @Test func removingOneProvidersKeyLeavesTheOthersIntact() async {
        let model = providers([.openai: MemoryKeys("sk-proj-0123456789"), .deepseek: MemoryKeys("sk-ds-0123456789")])
        await ProviderKeyBacking(model, provider: .openai).remove()
        #expect(!ProviderKeyBacking(model, provider: .openai).hasKey)
        #expect(ProviderKeyBacking(model, provider: .deepseek).hasKey)
    }

    @Test func anthropicRemoveDeletesTheAnthropicKeyOnly() async {
        let search = MemoryKeys("BSA-key-1234567890")
        let backing = AnthropicKeyBacking(settings(anthropic: MemoryKeys(longKey), search: search))
        #expect(backing.hasKey)
        await backing.remove()
        #expect(!backing.hasKey)
        #expect(backing.maskedKey() == nil)
        #expect(BraveKeyBacking(settings(search: search)).hasKey)
    }

    @Test func anthropicCheckTestsTheStoredKeyNeverADraft() async {
        let checkers = Checkers()
        let backing = AnthropicKeyBacking(settings(anthropic: MemoryKeys(longKey), checkers: checkers))
        await backing.check()
        #expect(checkers.checkedKeys == [longKey])
        #expect(backing.status == RowStatus(text: "Ready"))
    }

    @Test func anthropicRejectedKeyReportsItInTheStatusOnly() async {
        let checkers = Checkers()
        checkers.result = .invalid
        let backing = AnthropicKeyBacking(settings(anthropic: MemoryKeys(longKey), checkers: checkers))
        await backing.check()
        #expect(backing.status?.text == "Key Rejected")
        #expect(backing.detail == nil) // the status already says it
    }

    @Test func braveStatusIsSavedAndItHasNoCheck() async {
        let backing = BraveKeyBacking(settings(search: MemoryKeys("BSA-key-1234567890")))
        #expect(backing.status == RowStatus(text: "Saved"))
        await backing.check() // a no-op, never crashes
        #expect(BraveKeyBacking(settings()).status == nil)
    }

    @Test func braveSaveRejectsAMalformedKeyWithAMessage() async {
        let backing = BraveKeyBacking(settings())
        #expect(await backing.save("has a space") == false)
        #expect(backing.errorMessage == AgentSettingsModel.malformedSearchKeyMessage)
    }

    @Test func detailAppearsOnlyWhenItAddsToTheStatus() async {
        let valid = AnthropicKeyBacking(settings(anthropic: MemoryKeys(longKey)))
        await valid.check()
        #expect(valid.detail == nil)
        let checkers = Checkers()
        checkers.result = .error("Network down")
        let failed = AnthropicKeyBacking(settings(anthropic: MemoryKeys(longKey), checkers: checkers))
        await failed.check()
        #expect(failed.detail == "Network down")
    }

    @Test func providerSaveChecksTheKeyAndReportsTheCount() async {
        let backing = ProviderKeyBacking(providers(), provider: .openai)
        #expect(await backing.save("sk-proj-0123456789"))
        #expect(backing.status == RowStatus(text: "1 model"))
        #expect(backing.detail?.hasPrefix("Key is valid: 1 model, updated ") == true)
        #expect(backing.maskedKey() == "••••6789")
    }
}
