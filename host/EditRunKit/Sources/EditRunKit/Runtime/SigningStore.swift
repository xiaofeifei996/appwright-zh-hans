import Foundation

/// A sideloading store that can install Appwright and export its signing certificate.
public enum SigningStore: String, CaseIterable, Sendable {
    case sideStore, altStore

    public var displayName: String {
        switch self {
        case .sideStore: "SideStore"
        case .altStore: "AltStore"
        }
    }

    /// URL scheme of the store's certificate export route.
    public var certificateScheme: String {
        switch self {
        case .sideStore: "sidestore"
        case .altStore: "altstore-classic"
        }
    }

    /// Prefix of the UTType the store declares in an app it installed; the suffix is the app's bundle ID.
    public var installedTypePrefix: String {
        switch self {
        case .sideStore: "io.sidestore.Installed."
        case .altStore: "io.altstore.Installed."
        }
    }

    /// Schemes probed with `canOpenURL` (each must be listed in `LSApplicationQueriesSchemes`).
    public var querySchemes: [String] {
        switch self {
        case .sideStore: ["sidestore"]
        case .altStore: ["altstore-classic", "altstore"]
        }
    }
}
