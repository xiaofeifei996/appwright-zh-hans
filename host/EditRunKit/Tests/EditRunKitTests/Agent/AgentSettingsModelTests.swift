import Testing
import Foundation
@testable import EditRunKit

private final class MemoryKeyStore: AgentKeyStoring, @unchecked Sendable {
    var key: String?
    var failure: (any Error)?
    private(set) var saves: [String] = []
    init(_ key: String? = nil) { self.key = key }
    func readKey() throws -> String? { if let failure { throw failure }; return key }
    func saveKey(_ key: String) throws { if let failure { throw failure }; saves.append(key); self.key = key }
    func deleteKey() throws { if let failure { throw failure }; key = nil }
}

private struct StoreFailure: Error, LocalizedError { var errorDescription: String? { "Keychain unavailable (-25308)" } }

private final class MemoryPreferences: AgentPreferenceStoring {
    var id: String?
    var provider: String?
    init(_ id: String? = nil, provider: String? = nil) { self.id = id; self.provider = provider }
    func storedModelID() -> String? { id }
    func storeModelID(_ id: String) { self.id = id }
    func storedProviderID() -> String? { provider }
    func storeProviderID(_ id: String) { provider = id }
}

private final class FakeChecker: KeyChecking, @unchecked Sendable {
    let result: KeyCheck
    init(_ result: KeyCheck) { self.result = result }
    func checkKey() async -> KeyCheck { result }
}

/// Records what the model asked it to check, and optionally suspends until released.
private final class Checkers: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var made: [String] = []
    var result: KeyCheck = .valid
    func make(_ key: String) -> any KeyChecking {
        lock.withLock { made.append(key) }
        return FakeChecker(result)
    }
}

@MainActor
private func makeModel(store: MemoryKeyStore = MemoryKeyStore(), prefs: MemoryPreferences = MemoryPreferences(),
                       checkers: Checkers = Checkers(), search: MemoryKeyStore? = nil,
                       defaultModelID: String? = nil) -> AgentSettingsModel {
    AgentSettingsModel(keyStore: store, preferences: prefs, makeChecker: checkers.make, searchKeyStore: search,
                       defaultModelID: { defaultModelID })
}

@MainActor @Suite struct AgentSettingsModelTests {
    @Test func startsWithoutAKeyAndOnTheTablesOpusBeforeAnyListLoads() {
        let m = makeModel()
        #expect(!m.hasKey)
        #expect(m.model?.id == ModelMetadataTable.newestOpusID)
        #expect(m.testState == .idle)
    }

    @Test func anUpgradedUserWithAKeyButNoPickAndNoCachedListStillGetsOpus() throws {
        let m = makeModel(store: MemoryKeyStore("sk-ant-A"), prefs: MemoryPreferences(), defaultModelID: nil)
        let model = try #require(m.model)
        #expect(model.provider == .anthropic)
        #expect(model.id == ModelMetadataTable.newestOpusID)
        #expect(model.displayName.hasPrefix("Opus"))
    }

    @Test func theDefaultIsTheCatalogsPickOnAnthropic() {
        #expect(makeModel(defaultModelID: "claude-opus-5-5").model == .opus)
    }

    @Test func aStoredIDWithoutAProviderIsAnthropic() {
        let m = makeModel(store: MemoryKeyStore("sk-ant-x"), prefs: MemoryPreferences("claude-sonnet-5-5"),
                          defaultModelID: "claude-opus-5-5")
        #expect(m.hasKey)
        #expect(m.model == .sonnet)
    }

    @Test func aStoredModelIsKeptEvenWhenNoTableKnowsIt() {
        let model = makeModel(prefs: MemoryPreferences("claude-next-1"), defaultModelID: "claude-opus-5-5").model
        #expect(model?.id == "claude-next-1")
        #expect(model?.provider == .anthropic)
    }

    @Test func aStoredProviderIsRestored() {
        let model = makeModel(prefs: MemoryPreferences("gpt-5.5", provider: "openai")).model
        #expect(model?.provider == .openai)
        #expect(model?.id == "gpt-5.5")
        #expect(model?.prices != nil)
    }

    @Test func selectingAModelPersistsItsIDAndProvider() {
        let prefs = MemoryPreferences()
        let m = makeModel(prefs: prefs)
        m.select(.haiku)
        #expect(m.model == .haiku)
        #expect(prefs.id == "claude-haiku-5-5")
        #expect(prefs.provider == "anthropic")
    }

    @Test func savingTrimsAndStoresTheKey() {
        let store = MemoryKeyStore()
        let m = makeModel(store: store)
        #expect(m.saveKey("  \(sentinelKey)\n"))
        #expect(store.saves == [sentinelKey])
        #expect(m.hasKey)
        #expect(m.errorMessage == nil)
    }

    @Test(arguments: ["", "   ", "sk ant", "sk-ant-é"])
    func malformedKeysAreRejectedWithoutBeingStoredOrEchoed(draft: String) {
        let store = MemoryKeyStore()
        let m = makeModel(store: store)
        #expect(!m.saveKey(draft))
        #expect(store.saves.isEmpty)
        #expect(!m.hasKey)
        let message = m.errorMessage ?? ""
        #expect(!message.isEmpty)
        if !draft.trimmingCharacters(in: .whitespaces).isEmpty { #expect(!message.contains(draft)) }
    }

    @Test func aStoreFailureOnSaveIsReportedAndLeavesNoKey() {
        let store = MemoryKeyStore()
        store.failure = StoreFailure()
        let m = makeModel(store: store)
        #expect(!m.saveKey(sentinelKey))
        #expect(!m.hasKey)
        #expect(m.errorMessage == "Keychain unavailable (-25308)")
        #expect(!(m.errorMessage ?? "").contains(sentinelKey))
    }

    @Test func aStoreFailureOnReadIsReported() {
        let store = MemoryKeyStore("k")
        store.failure = StoreFailure()
        let m = makeModel(store: store)
        #expect(!m.hasKey)
        #expect(m.errorMessage != nil)
    }

    @Test func deletingClearsTheKeyAndTheTestResult() async {
        let m = makeModel(store: MemoryKeyStore(sentinelKey))
        await m.testKey(draft: "")
        #expect(m.testState == .valid)
        m.deleteKey()
        #expect(!m.hasKey)
        #expect(m.testState == .idle)
        #expect(m.loadKey() == nil)
    }

    @Test func aStoreFailureOnDeleteKeepsTheKeyAndReports() {
        let store = MemoryKeyStore(sentinelKey)
        let m = makeModel(store: store)
        store.failure = StoreFailure()
        m.deleteKey()
        #expect(m.hasKey)
        #expect(m.errorMessage != nil)
    }

    @Test func loadKeyReturnsTheStoredKeyForTheRunner() {
        #expect(makeModel(store: MemoryKeyStore(sentinelKey)).loadKey() == sentinelKey)
    }

    @Test func testingUsesTheTrimmedDraft() async {
        let checkers = Checkers()
        let m = makeModel(store: MemoryKeyStore("stored-key"), prefs: MemoryPreferences("claude-haiku-5-5"), checkers: checkers)
        await m.testKey(draft: "  draft-key\n")
        #expect(checkers.made == ["draft-key"])
    }

    @Test func testingFallsBackToTheStoredKeyWhenThereIsNoDraft() async {
        let checkers = Checkers()
        let m = makeModel(store: MemoryKeyStore("stored-key"), checkers: checkers)
        await m.testKey(draft: "  ")
        #expect(checkers.made == ["stored-key"])
    }

    @Test func testingWithNoKeyAtAllSaysSoWithoutCallingTheNetwork() async {
        let checkers = Checkers()
        let m = makeModel(checkers: checkers)
        await m.testKey(draft: "")
        #expect(m.testState == .failed("Enter a key first."))
        #expect(checkers.made.isEmpty)
    }

    @Test func checkResultsMapToTestStates() async {
        let checkers = Checkers()
        let m = makeModel(store: MemoryKeyStore("k"), checkers: checkers)
        checkers.result = .valid
        await m.testKey(draft: "")
        #expect(m.testState == .valid)
        checkers.result = .invalid
        await m.testKey(draft: "")
        #expect(m.testState == .invalid)
        checkers.result = .error("HTTP 500: oops")
        await m.testKey(draft: "")
        #expect(m.testState == .failed("HTTP 500: oops"))
    }

    @Test func theStateIsTestingWhileTheCheckRuns() async {
        let gate = Gate()
        let m = AgentSettingsModel(keyStore: MemoryKeyStore("k"), preferences: MemoryPreferences(),
                                   makeChecker: { _ in GatedChecker(gate: gate) })
        let task = Task { await m.testKey(draft: "") }
        while !gate.isWaiting { await Task.yield() }
        #expect(m.testState == .testing)
        gate.release(.valid)
        await task.value
        #expect(m.testState == .valid)
    }

    @Test func aTestStillRunningWhenANewKeyIsSavedCannotOverwriteTheNewState() async {
        let gate = Gate()
        let m = AgentSettingsModel(keyStore: MemoryKeyStore("old-key"), preferences: MemoryPreferences(),
                                   makeChecker: { _ in GatedChecker(gate: gate) })
        let task = Task { await m.testKey(draft: "") }
        while !gate.isWaiting { await Task.yield() }
        #expect(m.saveKey("new-key"))
        #expect(m.testState == .idle)
        gate.release(.valid) // the old key's answer arrives late
        await task.value
        #expect(m.testState == .idle, "a stale result must not report on the new key")
    }

    @Test func aTestStillRunningWhenTheKeyIsDeletedCannotResurrectAResult() async {
        let gate = Gate()
        let m = AgentSettingsModel(keyStore: MemoryKeyStore("old-key"), preferences: MemoryPreferences(),
                                   makeChecker: { _ in GatedChecker(gate: gate) })
        let task = Task { await m.testKey(draft: "") }
        while !gate.isWaiting { await Task.yield() }
        m.deleteKey()
        gate.release(.invalid)
        await task.value
        #expect(m.testState == .idle)
        #expect(!m.hasKey)
    }

    @Test func savingAKeyClearsAStaleTestResult() async {
        let m = makeModel(store: MemoryKeyStore("old"))
        await m.testKey(draft: "")
        #expect(m.testState == .valid)
        #expect(m.saveKey("new-key"))
        #expect(m.testState == .idle)
    }
}

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<KeyCheck, Never>?
    var isWaiting: Bool { lock.withLock { continuation != nil } }
    func wait() async -> KeyCheck { await withCheckedContinuation { c in lock.withLock { continuation = c } } }
    func release(_ result: KeyCheck) { lock.withLock { let c = continuation; continuation = nil; return c }?.resume(returning: result) }
}

private struct GatedChecker: KeyChecking {
    let gate: Gate
    func checkKey() async -> KeyCheck { await gate.wait() }
}

@Suite struct AgentBuildMappingTests {
    private let d = Diagnostic(file: "ContentView.swift", line: 4, column: 9, severity: .error, message: "boom")

    @Test func successMapsToSucceeded() {
        #expect(AgentBuildMapping.result(kind: .succeeded, diagnostics: [], message: nil) == .succeeded)
    }

    @Test func compileFailuresCarryTheirDiagnostics() {
        #expect(AgentBuildMapping.result(kind: .compileFailed, diagnostics: [d], message: nil) == .failed([d]))
    }

    @Test func aLinkFailureWithoutDiagnosticsBecomesOneUnknownFileError() {
        let result = AgentBuildMapping.result(kind: .linkFailed, diagnostics: [], message: "undefined symbol _main")
        guard case .failed(let diagnostics) = result, diagnostics.count == 1 else { Issue.record("got \(result)"); return }
        #expect(diagnostics[0].file == nil)
        #expect(diagnostics[0].severity == .error)
        #expect(diagnostics[0].message == "undefined symbol _main")
    }

    @Test func aCompileFailureWithNoDiagnosticsStillGivesTheModelSomething() {
        let result = AgentBuildMapping.result(kind: .compileFailed, diagnostics: [], message: nil)
        guard case .failed(let diagnostics) = result else { Issue.record("got \(result)"); return }
        #expect(diagnostics.count == 1 && !diagnostics[0].message.isEmpty)
    }

    @Test(arguments: [AgentBuildMapping.Kind.busy, .needsRestart, .packageFailed, .dependencyFailed, .setupFailed, .refused])
    func problemsTheModelCannotFixAreUnavailable(kind: AgentBuildMapping.Kind) {
        let result = AgentBuildMapping.result(kind: kind, diagnostics: [d], message: "why")
        #expect(result == .unavailable("why"))
    }

    @Test func unavailableAlwaysHasAMessage() {
        guard case .unavailable(let m) = AgentBuildMapping.result(kind: .needsRestart, diagnostics: [], message: nil) else {
            Issue.record("expected unavailable"); return
        }
        #expect(!m.isEmpty)
    }
}

@MainActor @Suite struct AgentSettingsSearchKeyTests {
    @Test func startsWithoutASearchKeyAndReflectsAnExistingOne() {
        #expect(!makeModel(search: MemoryKeyStore()).hasSearchKey)
        #expect(makeModel(search: MemoryKeyStore("BSA-abc")).hasSearchKey)
        #expect(!makeModel().hasSearchKey)
    }

    @Test func savingTrimsStoresAndNeverEchoesTheInput() {
        let search = MemoryKeyStore()
        let m = makeModel(search: search)
        #expect(m.saveSearchKey("  BSA-abc123 \n"))
        #expect(search.saves == ["BSA-abc123"])
        #expect(m.hasSearchKey)
        #expect(m.searchErrorMessage == nil)
        #expect(m.loadSearchKey() == "BSA-abc123")
    }

    @Test(arguments: ["", "   ", "two words", "bad\nkey", "ключ"])
    func aMalformedKeyIsRefusedWithoutEchoingIt(draft: String) {
        let search = MemoryKeyStore()
        let m = makeModel(search: search)
        #expect(!m.saveSearchKey(draft))
        #expect(m.searchErrorMessage == AgentSettingsModel.malformedSearchKeyMessage)
        #expect(!(m.searchErrorMessage ?? "").contains(draft.trimmingCharacters(in: .whitespacesAndNewlines)) || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(search.saves.isEmpty && !m.hasSearchKey)
    }

    @Test func clearingRemovesTheKey() {
        let search = MemoryKeyStore("BSA-abc")
        let m = makeModel(search: search)
        m.deleteSearchKey()
        #expect(!m.hasSearchKey)
        #expect(search.key == nil)
        #expect(m.loadSearchKey() == nil)
    }

    @Test func aStoreFailureIsReportedAndLeavesTheStateAlone() {
        let search = MemoryKeyStore("BSA-old")
        let m = makeModel(search: search)
        search.failure = StoreFailure()
        #expect(!m.saveSearchKey("BSA-new"))
        #expect(m.searchErrorMessage == "Keychain unavailable (-25308)")
        #expect(m.hasSearchKey)
        m.deleteSearchKey()
        #expect(m.hasSearchKey)
    }

    @Test func theTwoKeysAreIndependent() {
        let claude = MemoryKeyStore("sk-ant-x"), search = MemoryKeyStore()
        let m = makeModel(store: claude, search: search)
        m.saveSearchKey("BSA-abc")
        m.deleteKey()
        #expect(!m.hasKey && m.hasSearchKey)
        #expect(claude.saves.isEmpty)
    }
}

@MainActor @Suite struct AgentSettingsProviderKeyTests {
    private let local = CustomEndpointConfig(name: "Mac", baseURL: URL(string: "http://localhost:11434/v1")!,
                                             format: .openAIChat, modelID: "llama3")

    private func model(keys: [ModelProvider: MemoryKeyStore], custom: CustomEndpointConfig?) -> AgentSettingsModel {
        AgentSettingsModel(keyStore: keys[.anthropic] ?? MemoryKeyStore(), preferences: MemoryPreferences(),
                           makeChecker: Checkers().make, providerKeyStore: { keys[$0] }, customEndpoint: { custom })
    }

    @Test func eachProviderReadsItsOwnKey() {
        let m = model(keys: [.anthropic: MemoryKeyStore("sk-ant-A"), .openai: MemoryKeyStore("sk-proj-O"),
                             .deepseek: MemoryKeyStore(nil)], custom: nil)
        #expect(m.loadKey(for: .anthropic) == "sk-ant-A")
        #expect(m.loadKey(for: .openai) == "sk-proj-O")
        #expect(m.loadKey(for: .deepseek) == nil)
        #expect(m.loadKey(for: .openrouter) == nil)
    }

    @Test func thePickerOffersOnlyUsableProvidersStartingFromTheCurrentModel() {
        let m = AgentSettingsModel(keyStore: MemoryKeyStore("sk-ant-A"), preferences: MemoryPreferences("claude-opus-5-5"),
                                   makeChecker: Checkers().make, providerKeyStore: { _ in MemoryKeyStore() },
                                   customEndpoint: { local },
                                   models: { $0 == .custom ? [local.model] : [ModelMetadataTable.resolve(provider: $0, id: "m")] })
        let picker = m.picker(.chat)
        #expect(picker.groups.map(\.provider) == [.anthropic, .custom])
        #expect(picker.groups.first?.models.map(\.id) == ["claude-opus-5-5", "m"], "the current model stays listed")
    }

    @Test func aConfiguredCustomEndpointIsUsableWithoutAKey() {
        #expect(model(keys: [:], custom: local).loadKey(for: .custom) == "")
        #expect(model(keys: [.custom: MemoryKeyStore("sk-C")], custom: local).loadKey(for: .custom) == "sk-C")
        #expect(model(keys: [.custom: MemoryKeyStore("sk-C")], custom: nil).loadKey(for: .custom) == nil)
    }
}
