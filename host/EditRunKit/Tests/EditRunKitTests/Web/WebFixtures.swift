import Foundation
import Testing
@testable import EditRunKit

enum WebFixtures {
    static func data(_ name: String) throws -> Data {
        let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
        let url = try #require(Bundle.module.url(forResource: parts[0], withExtension: parts[1], subdirectory: "Fixtures/Web"))
        return try Data(contentsOf: url)
    }

    static func text(_ name: String) throws -> String { String(decoding: try data(name), as: UTF8.self) }

    /// Fixtures that stand in for article-style pages: the default read_page output must stay a small share of the raw bytes.
    static let articles = ["article-blog.html", "news-article.html", "docs-page.html"]

    static func url(for name: String) -> URL { URL(string: "https://blog.example.com/2026/\(name)")! }

    /// Extracts a fixture the way the reader does.
    static func document(_ name: String) throws -> PageDocument {
        PageExtractor.extract(html: try text(name), finalURL: url(for: name))
    }
}
