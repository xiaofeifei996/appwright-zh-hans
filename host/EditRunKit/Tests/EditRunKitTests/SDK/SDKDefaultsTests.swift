import Foundation
import Testing
@testable import EditRunKit

@Suite struct SDKDefaultsTests {
    private static func pin(_ version: String) -> SDKCatalog.Pin {
        SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: version, indexSHA256: String(repeating: "a", count: 64), resourceName: "iphoneos-\(version)")
    }
    private let catalog = SDKCatalog.Catalog(pins: [pin("27.3"), pin("27.2")])
    private let suite = "sdk-defaults-\(UUID().uuidString)"

    private func defaults(_ catalog: SDKCatalog.Catalog? = nil, storage: UserDefaults? = nil) -> SDKDefaults {
        SDKDefaults(storage: storage ?? UserDefaults(suiteName: suite)!, catalog: catalog ?? self.catalog)
    }

    @Test func nothingInstalledDefaultsToTheNewestCatalogVersion() {
        #expect(SDKDefaults.effectiveDefault(stored: nil, installed: [], catalog: catalog) == "27.3")
    }

    @Test func aStoredVersionThatIsInstalledWins() {
        #expect(SDKDefaults.effectiveDefault(stored: "27.2", installed: ["27.3", "27.2"], catalog: catalog) == "27.2")
    }

    @Test func noStoredVersionFollowsTheNewestInstalled() {
        #expect(SDKDefaults.effectiveDefault(stored: nil, installed: ["27.2"], catalog: catalog) == "27.2")
    }

    @Test func aDeletedStoredVersionFallsBackToTheNewestInstalled() {
        #expect(SDKDefaults.effectiveDefault(stored: "27.2", installed: ["27.3"], catalog: catalog) == "27.3")
    }

    @Test func deletingTheOnlyInstalledVersionFallsBackToTheNewestCatalogVersion() {
        #expect(SDKDefaults.effectiveDefault(stored: "27.2", installed: [], catalog: catalog) == "27.3")
    }

    @Test func installedVersionsAreComparedNumericallyNotAsStrings() {
        #expect(SDKDefaults.effectiveDefault(stored: nil, installed: ["27.9", "27.10"], catalog: catalog) == "27.10")
    }

    @Test func anEmptyCatalogWithNothingInstalledHasNoDefault() {
        #expect(SDKDefaults.effectiveDefault(stored: nil, installed: [], catalog: SDKCatalog.Catalog(pins: [])) == nil)
    }

    @Test func settingAnInstalledVersionIsRememberedAcrossInstances() throws {
        try defaults().setDefault("27.2", installed: ["27.3", "27.2"])
        #expect(defaults().current(installed: ["27.3", "27.2"]) == "27.2")
    }

    @Test func settingAVersionThatIsNotInstalledIsRefusedAndChangesNothing() throws {
        try defaults().setDefault("27.2", installed: ["27.2"])
        #expect(throws: SDKDefaultsError.notInstalled("27.3")) { try defaults().setDefault("27.3", installed: ["27.2"]) }
        #expect(defaults().current(installed: ["27.3", "27.2"]) == "27.2")
    }
}
