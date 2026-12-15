import Foundation

/// What must be true before a build can be installed and launched in the embedded runtime.
public enum LaunchPreflight {
    public enum Result: Equatable, Sendable { case ok, certificateMissing, extensionMissing }

    /// A missing extension wins over a missing certificate: importing one can't fix the other.
    public static func check(requiresCertificate: Bool, hasCertificate: Bool, extensionBundleId: String?) -> Result {
        guard let extensionBundleId, !extensionBundleId.isEmpty else { return .extensionMissing }
        if requiresCertificate && !hasCertificate { return .certificateMissing }
        return .ok
    }
}
