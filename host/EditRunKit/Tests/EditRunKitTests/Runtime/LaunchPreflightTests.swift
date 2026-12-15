import Testing
@testable import EditRunKit

@Suite struct LaunchPreflightTests {
    @Test func okWhenTheExtensionIsThereAndTheCertificateIsPresentOrNotNeeded() {
        #expect(LaunchPreflight.check(requiresCertificate: true, hasCertificate: true, extensionBundleId: "x.LiveProcess") == .ok)
        #expect(LaunchPreflight.check(requiresCertificate: false, hasCertificate: false, extensionBundleId: "stub.LiveProcess") == .ok)
    }

    @Test func certificateMissingWhenRequiredButAbsent() {
        #expect(LaunchPreflight.check(requiresCertificate: true, hasCertificate: false, extensionBundleId: "x.LiveProcess") == .certificateMissing)
    }

    @Test(arguments: [nil, ""] as [String?])
    func extensionMissingWhenNotRegistered(bundleId: String?) {
        #expect(LaunchPreflight.check(requiresCertificate: false, hasCertificate: true, extensionBundleId: bundleId) == .extensionMissing)
    }

    @Test func aMissingExtensionIsReportedBeforeAMissingCertificate() {
        // Importing a certificate can't fix a build without the extension, so don't send the user there.
        #expect(LaunchPreflight.check(requiresCertificate: true, hasCertificate: false, extensionBundleId: nil) == .extensionMissing)
    }
}
