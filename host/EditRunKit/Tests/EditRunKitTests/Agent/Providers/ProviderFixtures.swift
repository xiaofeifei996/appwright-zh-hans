import Foundation
import Testing

/// Hand-written provider responses in the recorded shape, under `Fixtures/Providers`.
enum ProviderFixtures {
    static func data(_ name: String) throws -> Data {
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        let url = try #require(Bundle.module.url(forResource: parts[0], withExtension: parts[1], subdirectory: "Fixtures/Providers"))
        return try Data(contentsOf: url)
    }
}
