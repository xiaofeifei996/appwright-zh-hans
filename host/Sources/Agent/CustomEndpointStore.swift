import EditRunKit
import Foundation

/// The custom endpoint's settings in UserDefaults. Never its key: that is in the Keychain (`KeychainKeyStore.custom`).
/// A stored value whose URL no longer validates reads as no endpoint.
struct CustomEndpointStore: CustomEndpointStoring {
    static let defaultsKey = "agentCustomEndpoint"
    let defaults: UserDefaults

    static let live = CustomEndpointStore(defaults: .standard)

    func load() -> CustomEndpointConfig? {
        defaults.data(forKey: Self.defaultsKey).flatMap(CustomEndpointConfig.decode)
    }

    func save(_ config: CustomEndpointConfig?) {
        if let config { defaults.set(config.encoded(), forKey: Self.defaultsKey) } else { defaults.removeObject(forKey: Self.defaultsKey) }
    }
}
