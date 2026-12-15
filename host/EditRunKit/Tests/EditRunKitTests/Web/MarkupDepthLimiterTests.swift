import Testing
import Foundation
import SwiftSoup
@testable import EditRunKit

@Suite struct MarkupDepthLimiterTests {
    private func depth(_ html: String) throws -> Int {
        final class Deepest: NodeVisitor, @unchecked Sendable {
            var value = 0
            func head(_ node: Node, _ depth: Int) throws { value = max(value, depth) }
            func tail(_ node: Node, _ depth: Int) throws {}
        }
        let visitor = Deepest()
        try NodeTraversor(visitor).traverse(try SwiftSoup.parse(html))
        return visitor.value
    }

    @Test(arguments: [
        "<html><body><div><p>Hello <b>there</b></p><ul><li>one<li>two</ul></div></body></html>",
        "<!doctype html><!-- <div><div> --><script>var a = '<div><div><div>';</script><p a='x>y'>text</p>",
        "plain text with a < b and <3",
    ])
    func ordinaryMarkupComesBackByteForByte(html: String) {
        #expect(MarkupDepthLimiter.limit(html, maxDepth: 4) == html)
    }

    @Test func aThousandUnclosedListItemsAreNotNesting() {
        let html = "<ul>" + String(repeating: "<li>item ", count: 1000) + "</ul>"
        #expect(MarkupDepthLimiter.limit(html, maxDepth: 8) == html)
    }

    @Test func tagLikeTextInsideScriptAndCommentsIsNotCounted() {
        let html = "<script>" + String(repeating: "<div>", count: 100) + "</script><!--" + String(repeating: "<span>", count: 100) + "-->"
        #expect(MarkupDepthLimiter.limit(html, maxDepth: 8) == html)
    }

    @Test(arguments: ["div", "span", "a", "b", "section"])
    func deepNestingIsCutToTheLimitAndKeepsEveryWord(tag: String) throws {
        let html = "<html><body>" + String(repeating: "<\(tag)>", count: 2000) + "first words" + String(repeating: "</\(tag)>", count: 2000) + " last words</body></html>"
        let limited = MarkupDepthLimiter.limit(html, maxDepth: 64)
        #expect(try depth(limited) <= 64 + 4, "html and body sit above the cap")
        let text = try SwiftSoup.parse(limited).text()
        #expect(text.contains("first words"))
        #expect(text.contains("last words"))
    }

    @Test func nestingJustUnderTheLimitIsLeftAlone() {
        let html = "<html><body>" + String(repeating: "<div>", count: 50) + "x" + String(repeating: "</div>", count: 50) + "</body></html>"
        #expect(MarkupDepthLimiter.limit(html, maxDepth: 64) == html)
    }

    @Test func deepNestingInsideAQuotedAttributeIsNotMistakenForTags() {
        let html = "<p title=\"" + String(repeating: "<div>", count: 100) + "\">text</p>"
        #expect(MarkupDepthLimiter.limit(html, maxDepth: 8) == html)
    }

    @Test func aLinkWrappingThousandsOfSpansParsesInTimeProportionalToItsSize() throws {
        // SwiftSoup's parse of an <a> around deep nesting grows with the square of the depth: 12,000 spans took 8 s.
        let html = "<html><body><p><a href=\"/x\">" + String(repeating: "<span>", count: 12_000) + "needle</a></p></body></html>"
        let start = ContinuousClock.now
        let text = PageExtractor.extract(html: html, finalURL: URL(string: "https://a.example/")!).sections.map(\.markdown).joined()
        #expect(text.contains("needle"))
        #expect(start.duration(to: .now) < .seconds(2))
    }

    // MARK: Bypasses found in review

    /// Depth of the page the parser builds from the limited markup, a few levels of html and body included.
    private func limitedDepth(_ html: String, maxDepth: Int = 16) throws -> Int { try depth(MarkupDepthLimiter.limit(html, maxDepth: maxDepth)) }

    @Test func unmatchedClosersDoNotLowerTheDepthCount() throws {
        let html = "<html><body>" + String(repeating: "<span></x>", count: 3000) + "needle</body></html>"
        #expect(try limitedDepth(html) <= 16 + 4)
    }

    @Test func aCloserPopsDownToItsOwnElement() {
        // </a> closes b and c as well, so four more opens fit under the limit of 4.
        let html = "<a><b><c></a><d><e><f><g>"
        #expect(MarkupDepthLimiter.limit(html, maxDepth: 4) == html)
    }

    @Test(arguments: ["br", "img", "input", "meta", "link", "hr", "wbr", "source", "area", "col", "embed", "track", "param", "base"])
    func voidElementsNeverCountAsNesting(tag: String) {
        let html = "<div>" + String(repeating: "<\(tag)>", count: 100) + "</div>"
        #expect(MarkupDepthLimiter.limit(html, maxDepth: 4) == html)
    }

    @Test func selfClosingTagsNeverCountAsNesting() {
        let html = String(repeating: "<div/><span />", count: 100)
        #expect(MarkupDepthLimiter.limit(html, maxDepth: 4) == html)
    }

    @Test(arguments: ["<!-->", "<!--->", "<!---->", "<!-- x -->", "<!-- x --!>", "<!x>", "<?php echo 1; ?>", "</3>", "</ x>", "</>"])
    func markupAfterACommentOrBogusCommentCountsTowardTheCap(opener: String) throws {
        let html = "<html><body>" + opener + String(repeating: "<div>", count: 300) + "needle</body></html>"
        #expect(try limitedDepth(html) <= 16 + 4)
    }

    @Test func aCommentOpenedInsideACommentClosesWhereTheParserCloses() throws {
        let html = "<html><body><!-- a <!--> " + String(repeating: "<div>", count: 300) + "needle</body></html>"
        #expect(try limitedDepth(html) <= 16 + 4)
    }

    @Test func cdataEndsAtItsOwnTerminatorNotAtTheFirstAngleBracket() {
        let html = "<![CDATA[ a > b " + String(repeating: "<div>", count: 100) + " ]]><p>x</p>"
        #expect(MarkupDepthLimiter.limit(html, maxDepth: 4) == html)
    }

    @Test(arguments: ["script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes"])
    func rawTextElementsHoldTagLikeTextUntilTheirMatchingCloseTag(tag: String) {
        let html = "<\(tag)>" + String(repeating: "<div>", count: 100) + "</\(tag)><p>after</p>"
        #expect(MarkupDepthLimiter.limit(html, maxDepth: 4) == html)
    }

    @Test func aLongerTagNameDoesNotEndARawTextElement() {
        let html = "<script>a</scriptx>" + String(repeating: "<div>", count: 100) + "</script>"
        #expect(MarkupDepthLimiter.limit(html, maxDepth: 4) == html)
    }

    @Test func aQuoteThatDoesNotFollowAnEqualsSignIsNotAnAttributeValue() throws {
        let html = "<html><body><div \">" + String(repeating: "<span>", count: 300) + "needle\"></body></html>"
        #expect(try limitedDepth(html) <= 16 + 4)
    }

    @Test(arguments: ["p_x", "a.b", "x:y", "em-x"])
    func aTagNameRunsToWhitespaceSlashOrBracket(name: String) throws {
        let html = "<html><body>" + String(repeating: "<\(name)>", count: 300) + "needle</body></html>"
        #expect(try limitedDepth(html) <= 16 + 4)
    }
}
