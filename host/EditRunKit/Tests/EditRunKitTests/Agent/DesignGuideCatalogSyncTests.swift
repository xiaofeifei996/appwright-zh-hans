import Testing
import Foundation
@testable import EditRunKit

/// `host/Resources/DesignGuide/index.json` is the one source of slugs, titles and one-liners. The catalog is generated
/// from it (scripts/gen-design-guide-catalog.py) so the system prompt stays a static string.
struct DesignGuideCatalogSyncTests {
    private struct Entry: Decodable { let slug: String; let title: String; let oneLine: String }

    static let guideDirectory: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }   // Agent, EditRunKitTests, Tests, EditRunKit, host
        return url.appendingPathComponent("Resources/DesignGuide")
    }()

    @Test func catalogMatchesIndexJSON() throws {
        let data = try Data(contentsOf: Self.guideDirectory.appendingPathComponent("index.json"))
        let entries = try JSONDecoder().decode([Entry].self, from: data)
        let generated = DesignGuideCatalog.topics.map { Entry(slug: $0.slug, title: $0.title, oneLine: $0.oneLine) }
        #expect(generated.map(\.slug) == entries.map(\.slug), "Run scripts/gen-design-guide-catalog.py")
        #expect(generated.map(\.title) == entries.map(\.title), "Run scripts/gen-design-guide-catalog.py")
        #expect(generated.map(\.oneLine) == entries.map(\.oneLine), "Run scripts/gen-design-guide-catalog.py")
    }
}
