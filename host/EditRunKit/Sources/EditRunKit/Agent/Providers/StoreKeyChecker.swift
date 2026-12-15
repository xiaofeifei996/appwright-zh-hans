import Foundation

/// Checks a key by refreshing its provider's model list through the store, so a passing check also caches the list
/// (and with it the new-chat default) instead of discarding what it fetched.
public struct StoreKeyChecker: KeyChecking {
    let lists: any ModelListStoring
    let endpoint: ProviderEndpoint
    let key: String

    public init(lists: any ModelListStoring, endpoint: ProviderEndpoint, key: String) {
        self.lists = lists; self.endpoint = endpoint; self.key = key
    }

    public func checkKey() async -> KeyCheck {
        switch await lists.forceRefresh(endpoint, key: key).outcome {
        case .fetched, .cached: .valid
        case .invalid: .invalid
        case .failed(let message): .error(message)
        }
    }
}
