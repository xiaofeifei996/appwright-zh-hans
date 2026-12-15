import Testing
import Foundation
@testable import EditRunKit

/// Checks the bundled guide itself (`host/Resources/DesignGuide`), not the code that serves it.
struct DesignGuideContentTests {
    /// About 800 tokens of English at roughly 4 characters a token; each topic is one tool result.
    static let maxCharactersPerTopic = 3_200

    private var directory: URL { DesignGuideCatalogSyncTests.guideDirectory }

    private func markdownFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".md") }.sorted()
    }

    @Test func everyCatalogTopicHasANonEmptyFileWithinTheCap() throws {
        for topic in DesignGuideCatalog.topics {
            let text = try String(contentsOf: directory.appendingPathComponent("\(topic.slug).md"), encoding: .utf8)
            #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(topic.slug) is empty")
            #expect(text.count <= Self.maxCharactersPerTopic, "\(topic.slug) is \(text.count) characters")
        }
    }

    @Test func noMarkdownFileIsMissingFromTheCatalog() throws {
        #expect(try markdownFiles() == DesignGuideCatalog.topics.map { "\($0.slug).md" }.sorted())
    }

    @Test func noTopicContainsAURL() throws {
        for name in try markdownFiles() {
            let text = try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
            #expect(!text.contains("http://") && !text.contains("https://"), "\(name) has a URL")
        }
    }
}
