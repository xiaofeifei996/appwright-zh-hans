import Testing
import Foundation

/// Entitlements decide what iOS lets the app do, and a stray key can break SideStore re-signing or App Review.
/// Changing one is deliberate: update the expected set here in the same commit.
@Suite struct EntitlementsGuardTests {
    private static let hostDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func keys(_ relativePath: String) throws -> Set<String> {
        let data = try Data(contentsOf: Self.hostDirectory.appendingPathComponent(relativePath))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        return Set(plist.keys)
    }

    @Test(arguments: [
        ("OnDeviceSwift.entitlements", Set(["com.apple.developer.kernel.increased-memory-limit"])),
        ("LiveProcess/LiveProcess.entitlements", Set<String>(["com.apple.developer.kernel.increased-memory-limit", "get-task-allow"])),
        ("OnDeviceSwiftActivity/OnDeviceSwiftActivity.entitlements", Set<String>()),
    ])
    func entitlementKeysMatchTheExpectedSet(path: String, expected: Set<String>) throws {
        #expect(try keys(path) == expected, "\(path) entitlements changed; update the expected set if intended")
    }
}
