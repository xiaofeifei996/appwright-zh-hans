import Testing
import Foundation
@testable import EditRunKit

/// Answers a forced refresh with a set outcome and keeps what a successful one fetched, like the real store.
private actor OutcomeLists: ModelListStoring {
    nonisolated let saved = Box<[ModelListEntry]?>(nil)
    let outcome: ModelListState.Outcome
    private(set) var keys: [String] = []
    init(_ outcome: ModelListState.Outcome) { self.outcome = outcome }
    nonisolated func cached(_ endpoint: ProviderEndpoint) -> (entries: [ModelListEntry], fetchedAt: Date)? {
        saved.value.map { ($0, .distantPast) }
    }
    func refreshIfStale(_ endpoint: ProviderEndpoint, key: String) async -> ModelListState { await forceRefresh(endpoint, key: key) }
    func forceRefresh(_ endpoint: ProviderEndpoint, key: String) async -> ModelListState {
        keys.append(key)
        let entries = [ModelListEntry(id: "claude-opus-6-0", family: "opus")]
        if outcome == .fetched { saved.mutate { $0 = entries } }
        return ModelListState(entries: outcome == .fetched ? entries : [], fetchedAt: nil, outcome: outcome)
    }
    func remove(_ endpoint: ProviderEndpoint) {}
}

@Suite struct StoreKeyCheckerTests {
    @Test func aPassingCheckIsValidAndLeavesTheListCachedForTheDefault() async {
        let lists = OutcomeLists(.fetched)
        let result = await StoreKeyChecker(lists: lists, endpoint: .anthropic, key: "sk-ant-A").checkKey()
        #expect(result == .valid)
        #expect(await lists.keys == ["sk-ant-A"])
        #expect(ModelCatalog.defaultModelID(in: lists.cached(.anthropic)?.entries ?? [], lastUsed: nil) == "claude-opus-6-0")
    }

    @Test(arguments: [(ModelListState.Outcome.invalid, KeyCheck.invalid), (.failed("offline"), .error("offline"))])
    func otherOutcomesMapToTheirChecks(outcome: ModelListState.Outcome, expected: KeyCheck) async {
        #expect(await StoreKeyChecker(lists: OutcomeLists(outcome), endpoint: .anthropic, key: "k").checkKey() == expected)
    }
}
