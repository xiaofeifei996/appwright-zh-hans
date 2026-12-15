import Foundation

/// What the shared key screen shows and enables, from its inputs alone.
public struct KeyScreenRules: Equatable, Sendable {
    public let supportsCheck: Bool
    public let hasKey: Bool
    public let draft: String
    /// A save or a check is running.
    public let isBusy: Bool
    /// What the secret is called: "key", or "token" for GitHub.
    public let noun: String

    public init(supportsCheck: Bool, hasKey: Bool, draft: String, isBusy: Bool, noun: String = "key") {
        self.supportsCheck = supportsCheck; self.hasKey = hasKey; self.draft = draft; self.isBusy = isBusy; self.noun = noun
    }

    public var canSave: Bool { !isBusy && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public var showsCheck: Bool { supportsCheck && hasKey }
    public var canCheck: Bool { showsCheck && !isBusy }
    public var showsRemove: Bool { hasKey }
    public var prompt: String { hasKey ? "Paste a new \(noun)" : "Paste your \(noun)" }

    private static let dots = "••••"
    private static let suffixLength = 4

    /// "••••" plus the last 4 characters. A key of 2×4 characters or fewer shows only the dots, so a short key is
    /// never mostly revealed.
    public static func mask(_ key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > suffixLength * 2 else { return dots }
        return dots + trimmed.suffix(suffixLength)
    }
}

/// Which provider's key a key screen edits.
public enum KeyScreenKind: Hashable, Sendable {
    case anthropic
    case provider(ModelProvider)
    case braveSearch
}

/// What differs between the five key screens.
public struct KeyScreenSpec: Equatable, Sendable {
    public let title: String
    /// The secure field's accessibility label.
    public let fieldLabel: String
    /// Where "Get a key" goes.
    public let keysURL: URL
    public let supportsCheck: Bool
    /// The only host the key is sent to.
    public let host: String
    /// The one-sentence footer under the key screen.
    public let footer: String
    /// What the "Remove Key" confirmation says will change.
    public let removeMessage: String
    /// What the secret is called in the screen's buttons: "key", or "token".
    public var noun = "key"
    /// "Key" or "Token", for titles and buttons.
    public var titleNoun: String { noun.prefix(1).uppercased() + noun.dropFirst() }

    public static func `for`(_ kind: KeyScreenKind) -> KeyScreenSpec {
        switch kind {
        case .anthropic:
            // The keys page is from platform.claude.com/docs/en/get-api-key, checked 2026-12-09.
            return make("Anthropic", host: ProviderEndpoint.anthropic.host, keys: "https://platform.claude.com/keys/api-keys",
                        remove: "You'll need to enter it again to use the agent.")
        case .braveSearch:
            return make("Web Search", label: "Brave Search key", host: URL(string: BraveSearchClient.endpoint)?.host,
                        keys: "https://api-dashboard.search.brave.com/", check: false,
                        remove: "The agent can still read pages, but it can't search the web.",
                        footer: { "Sent only to \($0); without a key the agent can read pages but can't search." })
        case .provider(let provider):
            let keys: String
            switch provider {
            case .openai: keys = "https://platform.openai.com/api-keys"
            case .deepseek: keys = "https://platform.deepseek.com/api_keys"
            default: keys = "https://openrouter.ai/settings/keys"
            }
            return make(provider.displayName, host: ProviderEndpoint.builtIn(provider)?.host, keys: keys,
                        remove: "Chats on \(provider.displayName) models will ask for a key again.")
        }
    }

    private static func make(_ title: String, label: String? = nil, host: String?, keys: String, check: Bool = true,
                             remove: String, footer: ((String) -> String)? = nil) -> KeyScreenSpec {
        let host = host ?? ""
        return KeyScreenSpec(title: title, fieldLabel: label ?? "\(title) API key", keysURL: URL(string: keys)!,
                             supportsCheck: check, host: host, footer: footer?(host) ?? "Sent only to \(host).",
                             removeMessage: remove)
    }
}
