import Testing
import Foundation
@testable import EditRunKit

@Suite struct PageSlicerTests {
    private func text(_ result: SliceResult) -> String {
        if case .text(let text) = result { return text }
        if case .error(let message) = result { Issue.record("error: \(message)") }
        return ""
    }

    private func error(_ result: SliceResult) -> String? {
        if case .error(let message) = result { return message }
        return nil
    }

    private func doc(_ name: String) throws -> PageDocument { try WebFixtures.document(name) }

    @Test func theOutlineStartsWithTitleAndURLAndListsEverySection() throws {
        let page = try doc("docs-page.html")
        let out = text(PageSlicer.slice(page, .outline))
        #expect(out.hasPrefix("# TideKit Guide — Documentation — https://blog.example.com/2026/docs-page.html\n"))
        for heading in ["Overview", "Quick start", "Migration from version 1", "Deprecated APIs"] { #expect(out.contains(heading)) }
        #expect(out.contains("more sections; pass section to read one."))
    }

    @Test func outlineSizesAddUpToTheWholePage() throws {
        let page = try doc("docs-page.html")
        let entries = PageSlicer.outline(page)
        #expect(entries.count == page.sections.count)
        #expect(entries.reduce(0) { $0 + $1.bytes } == page.sections.reduce(0) { $0 + $1.markdown.utf8.count })
        #expect(page.sections.count >= 12)
        #expect(page.characterCount > 8 * 1024)
    }

    @Test func theDefaultSliceRespectsTheChunkCap() throws {
        let page = try doc("docs-page.html")
        let out = text(PageSlicer.slice(page, .outline))
        #expect(out.utf8.count <= PageSlicer.chunkBytes + PageSlicer.maxOverheadBytes)
    }

    @Test func aSmallPageIsReturnedWholeWithoutAMoreNote() throws {
        let page = try doc("article-blog.html")
        let out = text(PageSlicer.slice(page, .outline))
        #expect(out.contains("Drawing the chart"))
        #expect(out.contains("Thanks for reading."))
        #expect(!out.contains("more section"))
    }

    @Test func aSectionIsReturnedAloneAndCutAtTheCap() throws {
        let big = PageDocument(title: "T", finalURL: "https://e.com/", sections: [
            .init(heading: "A", level: 2, markdown: "## A\n\nsmall"),
            .init(heading: "B", level: 2, markdown: "## B\n\n" + (0..<400).map { "Paragraph \($0) " + String(repeating: "word ", count: 20) }.joined(separator: "\n\n")),
        ], links: [])
        let out = text(PageSlicer.slice(big, .section(2)))
        #expect(out.contains("## B"))
        #expect(!out.contains("small"))
        #expect(out.utf8.count <= PageSlicer.chunkBytes + PageSlicer.maxOverheadBytes)
        #expect(out.contains("cut"))
        #expect(!out.contains("Paragraph 399"))
        #expect(!text(PageSlicer.slice(big, .section(1))).contains("cut"))
    }

    @Test(arguments: [0, -1, 99])
    func anOutOfRangeSectionListsTheValidRange(n: Int) throws {
        let page = try doc("docs-page.html")
        let message = error(PageSlicer.slice(page, .section(n)))
        #expect(message?.contains("1 to \(page.sections.count)") == true)
    }

    @Test func aQueryPicksTheParametersSection() throws {
        let page = try doc("api-reference.html")
        let out = text(PageSlicer.slice(page, .query("station id parameter")))
        #expect(out.contains("The station id parameter is required"))
        #expect(out.contains("| station | string |"))
        #expect(out.utf8.count <= PageSlicer.chunkBytes + PageSlicer.maxOverheadBytes)
        #expect(!out.contains("Rate limits"))
    }

    @Test func queryMatchesComeBackInPageOrderWithTheirSectionNumbers() throws {
        let page = try doc("api-reference.html")
        let out = text(PageSlicer.slice(page, .query("stations")))
        let numbers = out.components(separatedBy: "[section ").dropFirst().compactMap { Int($0.prefix { $0.isNumber }) }
        #expect(numbers.count >= 2)
        #expect(numbers == numbers.sorted())
    }

    @Test func aQueryWithNoHitSaysSoAndPointsAtTheOutline() throws {
        let message = error(PageSlicer.slice(try doc("api-reference.html"), .query("zebra")))
        #expect(message?.contains("zebra") == true)
        #expect(message?.contains("outline") == true)
    }

    @Test func linksAreCappedAtSixty() throws {
        let page = try doc("links-heavy.html")
        #expect(page.links.count == 90)
        let out = text(PageSlicer.slice(page, .links))
        #expect(out.contains("[60] Resource 59 — https://links.example.com/r/59"))
        #expect(!out.contains("[61]"))
        #expect(out.contains("+30 more"))
    }

    @Test func aPageWithNoLinksSaysSo() throws {
        let page = PageDocument(title: "T", finalURL: "https://e.com/", sections: [], links: [])
        #expect(text(PageSlicer.slice(page, .links)).contains("no links"))
    }
}
