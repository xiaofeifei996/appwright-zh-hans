import Foundation

/// One way to hand Appwright a signing certificate.
public enum CertificateImportOption: Hashable, Sendable {
    case store(SigningStore)
    case file
}

/// Finds which store installed Appwright, using injected probes so it stays pure.
///
/// Mirrors LiveContainer: a store that installs an app declares the UTType `<prefix><bundleId>` in it.
/// The bundle ID is the runtime one, so the team-ID suffix a store appends is included. Without a type,
/// fall back to whether a store's URL scheme can be opened.
public struct StoreDetector {
    private let bundleId: String
    private let isTypeDeclared: (String) -> Bool
    private let canOpen: (String) -> Bool

    public init(bundleId: String,
                isTypeDeclared: @escaping (String) -> Bool,
                canOpen: @escaping (String) -> Bool) {
        self.bundleId = bundleId
        self.isTypeDeclared = isTypeDeclared
        self.canOpen = canOpen
    }

    /// SideStore wins ties in both probes, as in upstream LiveContainer.
    public func detect() -> SigningStore? {
        SigningStore.allCases.first { isTypeDeclared($0.installedTypePrefix + bundleId) }
            ?? SigningStore.allCases.first { $0.querySchemes.contains(where: canOpen) }
    }

    /// The detected store first, then the other, then the file import.
    public static func importOptions(detected: SigningStore?) -> [CertificateImportOption] {
        let stores = (detected.map { [$0] } ?? []) + SigningStore.allCases.filter { $0 != detected }
        return stores.map(CertificateImportOption.store) + [.file]
    }
}
