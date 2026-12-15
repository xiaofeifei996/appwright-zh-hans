import Foundation
import Observation

/// The optional GitHub personal access token, used only to import private repos. The token lives in `store` (the
/// Keychain in the app); `token()` reads it each time, so an import always uses the current one.
@MainActor @Observable
public final class GitHubTokenModel {
    public private(set) var hasToken: Bool
    public private(set) var errorMessage: String?
    @ObservationIgnored private let store: any AgentKeyStoring

    public init(store: any AgentKeyStoring) {
        self.store = store
        hasToken = ((try? store.readKey()) ?? nil) != nil
    }

    /// The stored token, or nil when there is none or it can't be read.
    public func token() -> String? { (try? store.readKey()) ?? nil }

    /// Stores a pasted token, trimmed; refuses one with spaces or control characters. Returns whether it was saved.
    public func save(_ draft: String) -> Bool {
        let token = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GitHubAuth.isWellFormed(token) else {
            errorMessage = "That isn't a GitHub token: tokens have no spaces or special characters."
            return false
        }
        do {
            try store.saveKey(token)
            hasToken = true
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    public func remove() {
        do {
            try store.deleteKey()
            hasToken = false
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// The GitHub token on the shared key screen. It has no check: a bad token shows up as an import error.
@MainActor
public struct GitHubTokenBacking: KeyScreenBacking {
    private let model: GitHubTokenModel
    public init(_ model: GitHubTokenModel) { self.model = model }

    public var hasKey: Bool { model.hasToken }
    public var status: RowStatus? { hasKey ? RowStatus(text: "Saved") : nil }
    public var detail: String? { nil }
    public var errorMessage: String? { model.errorMessage }

    public func maskedKey() -> String? { model.token().map(KeyScreenRules.mask) }
    public func save(_ draft: String) async -> Bool { model.save(draft) }
    public func check() async {}
    public func remove() async { model.remove() }
}

extension KeyScreenSpec {
    /// The GitHub token screen. Not a `KeyScreenKind`: it isn't a model provider and isn't reached from the welcome flow.
    public static let gitHub = KeyScreenSpec(
        title: "GitHub", fieldLabel: "GitHub personal access token",
        keysURL: URL(string: "https://github.com/settings/personal-access-tokens")!, supportsCheck: false,
        host: GitHubAuth.apiHost,
        footer: "Optional, for private repos only. Sent only to \(GitHubAuth.apiHost); read-only Contents access is enough.",
        removeMessage: "Private repos can't be imported until you add a token again.", noun: "token")
}
