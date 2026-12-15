import Testing
import Foundation
@testable import EditRunKit

private final class TokenKeys: AgentKeyStoring, @unchecked Sendable {
    var key: String?
    var failsSave = false
    func readKey() throws -> String? { key }
    func saveKey(_ key: String) throws {
        if failsSave { throw CocoaError(.fileWriteNoPermission) }
        self.key = key
    }
    func deleteKey() throws { key = nil }
}

@MainActor
@Suite struct GitHubTokenModelTests {
    @Test func aPastedTokenIsTrimmedSavedAndMasked() async {
        let keys = TokenKeys()
        let model = GitHubTokenModel(store: keys)
        let backing = GitHubTokenBacking(model)
        #expect(!backing.hasKey && model.token() == nil)
        #expect(await backing.save("  github_pat_abcdef123456\n"))
        #expect(keys.key == "github_pat_abcdef123456")
        #expect(backing.hasKey && model.token() == "github_pat_abcdef123456")
        #expect(backing.maskedKey() == "••••3456")
    }

    @Test func aTokenWithSpacesOrControlCharactersIsRefused() async {
        let keys = TokenKeys()
        let model = GitHubTokenModel(store: keys)
        #expect(await !GitHubTokenBacking(model).save("ghp_abc def"))
        #expect(keys.key == nil && model.errorMessage != nil)
    }

    @Test func removeForgetsTheToken() async {
        let keys = TokenKeys()
        keys.key = "ghp_abcdefgh1234"
        let model = GitHubTokenModel(store: keys)
        #expect(model.hasToken)
        await GitHubTokenBacking(model).remove()
        #expect(!model.hasToken && keys.key == nil && model.token() == nil)
    }

    @Test func aKeychainFailureIsShownAndNothingChanges() async {
        let keys = TokenKeys()
        keys.failsSave = true
        let model = GitHubTokenModel(store: keys)
        #expect(await !GitHubTokenBacking(model).save("ghp_abcdefgh1234"))
        #expect(!model.hasToken && model.errorMessage != nil)
    }

    @Test func theTokenScreenSaysTokenNotKey() {
        let rules = KeyScreenRules(supportsCheck: false, hasKey: false, draft: "", isBusy: false, noun: KeyScreenSpec.gitHub.noun)
        #expect(rules.prompt == "Paste your token")
        #expect(KeyScreenSpec.gitHub.titleNoun == "Token")
        #expect(KeyScreenSpec.for(.anthropic).titleNoun == "Key")
    }
}
