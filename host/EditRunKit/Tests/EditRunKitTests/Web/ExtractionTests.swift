import Testing
import Foundation
@testable import EditRunKit

@Suite struct ExtractionTests {
    private func body(_ name: String) throws -> String {
        try WebFixtures.document(name).sections.map(\.markdown).joined(separator: "\n\n")
    }

    @Test func theBlogArticleMatchesItsGoldenMarkdown() throws {
        let golden = try WebFixtures.text("article-blog.md").trimmingCharacters(in: .newlines)
        #expect(try body("article-blog.html") == golden)
    }

    @Test(arguments: WebFixtures.articles)
    func boilerplateNeverReachesTheText(name: String) throws {
        let text = try body(name)
        for junk in ["cookies", "Accept all", "Subscribe now", "hidden from readers", "Popular story", "Legal page", "Leave a comment",
                     "Share on Facebook", "Related story headline", "Sign up for our newsletter", "Comments (212)",
                     "__ANALYTICS__", "margin:", "Maps 0", "Search"] {
            #expect(!text.contains(junk), "\(name) kept \(junk)")
        }
    }

    @Test func theTitleComesFromTheTitleElement() throws {
        #expect(try WebFixtures.document("article-blog.html").title == "Charting the Tides with SwiftUI — Harbor Notes")
    }

    @Test func aPageWithoutArticleOrMainKeepsTheStoryBodyByTextDensity() throws {
        let text = try body("news-article.html")
        #expect(text.hasPrefix("# New floating pier set to open in spring"))
        #expect(text.contains("Elena Ortiz"))
        #expect(text.contains("public open day"))
    }

    @Test func linksAreNumberedByFirstAppearanceAndDeduplicated() throws {
        let doc = try WebFixtures.document("article-blog.html")
        #expect(doc.links.map(\.url) == ["https://blog.example.com/tags/swiftui", "https://api.example.org/tides"])
        #expect(doc.links.map(\.text) == ["SwiftUI", "tide API"])
        let text = doc.sections.map(\.markdown).joined()
        #expect(!text.contains("https://"))
        #expect(!text.contains("mailto"))
        #expect(!text.contains("javascript"))
    }

    @Test func relativeLinksResolveAgainstTheFinalURL() throws {
        let doc = PageExtractor.extract(html: "<main><p>See <a href=\"../next?x=1\">next</a>, <a href=\"#top\">top</a> and <a href=\"//cdn.example.net/a\">cdn</a>. Enough words to count as a page with real content in it for sure, yes.</p></main>",
                                        finalURL: URL(string: "https://example.com/a/b/c")!)
        #expect(doc.links.map(\.url) == ["https://example.com/a/next?x=1", "https://cdn.example.net/a"])
    }

    @Test func tablesAndCodeSurvive() throws {
        let text = try body("article-blog.html")
        #expect(text.contains("| Name | Meaning |\n| --- | --- |\n| station | Station id |"))
        #expect(text.contains("```swift\nlet (data, _) = try await URLSession.shared.data(from: url)"))
    }

    @Test func sectionsSplitAtHeadingsAndAPreHeadingIntroGetsItsOwnSection() throws {
        let doc = PageExtractor.extract(html: "<main><p>Intro words here that are plenty long enough to matter to anybody reading the page.</p><h2>One</h2><p>a</p><h3>Two</h3><p>b</p></main>",
                                        finalURL: URL(string: "https://example.com/")!)
        #expect(doc.sections.map(\.heading) == [nil, "One", "Two"])
        #expect(doc.sections.map(\.level) == [0, 2, 3])
        #expect(doc.sections[1].markdown == "## One\n\na")
    }

    @Test func aJavaScriptShellYieldsAlmostNoText() throws {
        #expect(try body("js-shell.html").count < 200)
    }

    @Test func nestedListsKeepTheirStructure() {
        let doc = PageExtractor.extract(html: "<main><h2>L</h2><ul><li>a<ul><li>b</li></ul></li><li>c</li></ul><ol><li>x</li><li>y</li></ol></main>",
                                        finalURL: URL(string: "https://example.com/")!)
        #expect(doc.sections[0].markdown == "## L\n\n- a\n  - b\n- c\n\n1. x\n2. y")
    }

    @Test func plainTextAndMarkdownBecomeSectionsWithoutParsing() throws {
        let md = PageExtractor.plain(try WebFixtures.text("readme.md"), kind: .markdown, title: "readme", finalURL: WebFixtures.url(for: "readme.md"))
        #expect(md.sections.map(\.heading) == ["TideKit", "Install", "Usage"])
        #expect(md.sections[1].markdown.contains("# not a heading"))
        let txt = PageExtractor.plain(try WebFixtures.text("plain.txt"), kind: .text, title: "plain", finalURL: WebFixtures.url(for: "plain.txt"))
        #expect(txt.sections.count == 1)
    }
}
