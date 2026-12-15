import Foundation
import Testing
@testable import EditRunKit

@Suite struct LegacyModuleCacheTests {
    private let targets = ["ios", "sim"]

    @Test func unversionedCacheFoldersAreLegacy() {
        #expect(ModuleCachePath.isLegacy("ModuleCache-ios", targets: targets))
        #expect(ModuleCachePath.isLegacy("ModuleCache-sim", targets: targets))
    }

    @Test func versionedFoldersAndOtherNamesAreKept() {
        let current = ModuleCachePath.url(caches: URL(fileURLWithPath: "/c"), target: "ios", sdkVersion: "27.2").lastPathComponent
        #expect(!ModuleCachePath.isLegacy(current, targets: targets))
        #expect(!ModuleCachePath.isLegacy("Build", targets: targets))
        #expect(!ModuleCachePath.isLegacy("ModuleCache-mac", targets: targets))
        #expect(!ModuleCachePath.isLegacy("ModuleCache-", targets: targets))
    }

    @Test func removeLegacyDeletesOnlyLegacyFolders() throws {
        let dir = try TempDir("legacycache")
        let fm = FileManager.default
        for name in ["ModuleCache-ios", "ModuleCache-ios-27.2", "Build"] {
            try fm.createDirectory(at: dir.url.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        ModuleCachePath.removeLegacy(in: dir.url, targets: targets)
        let left = Set(try fm.contentsOfDirectory(atPath: dir.url.path))
        #expect(left == ["ModuleCache-ios-27.2", "Build"])
    }
}
