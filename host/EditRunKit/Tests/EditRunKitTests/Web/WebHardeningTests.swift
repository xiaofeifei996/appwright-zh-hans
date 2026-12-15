import Testing
import Foundation
@testable import EditRunKit

/// Runs `work` on a thread with a small stack, like the pool threads the reader extracts on, so runaway recursion
/// overflows here rather than only on a device.
private final class ResultBox<T>: @unchecked Sendable { var value: T? }

private func onSmallStack<T: Sendable>(_ work: @escaping @Sendable () -> T) -> T {
    let box = ResultBox<T>()
    let done = DispatchSemaphore(value: 0)
    let thread = Thread { box.value = work(); done.signal() }
    thread.stackSize = 512 * 1024
    thread.start()
    done.wait()
    return box.value!
}

private let pageURL = URL(string: "https://blog.example.com/p")!
private func markdown(_ page: PageDocument) -> String { page.sections.map(\.markdown).joined(separator: "\n\n") }

private func page(sections: [String] = ["body"], title: String = "T", links: [PageDocument.Link] = []) -> PageDocument {
    PageDocument(title: title, finalURL: pageURL.absoluteString,
                 sections: sections.map { .init(heading: nil, level: 0, markdown: $0) }, links: links)
}

private func sliceText(_ result: SliceResult) -> String {
    if case .text(let text) = result { return text }
    if case .error(let message) = result { Issue.record("error: \(message)") }
    return ""
}

// MARK: Content-Type

@Suite struct ContentTypeParsingTests {
    @Test(arguments: [";", " ; ", ";;", ";charset=utf-8", "; charset=utf-8"])
    func aHeaderWithNoMediaTypeIsTreatedAsMissingNotACrash(header: String) {
        #expect(PageContentType(header: header) == nil)
    }

    @Test func aMediaTypeWithParametersStillParses() throws {
        let type = try #require(PageContentType(header: "Text/HTML ; charset=\"ISO-8859-1\""))
        #expect(type.mime == "text/html")
        #expect(type.charset == "ISO-8859-1")
    }
}

// MARK: Deep nesting

@Suite struct DeepNestingTests {
    private static let needle = "needle-in-the-depths"

    /// Deeper than the renderer's cap but under the markup limit (200), and well past both (1000).
    private static let depths = [200, 1000]
    private static let shapes = ["divs", "spans in a paragraph", "lists", "blockquotes", "tables", "spans in a link"]

    private static func html(_ shape: String, depth: Int) -> String {
        func nest(_ open: String) -> String { "<html><body><article>" + String(repeating: open, count: depth) + needle + "</article></body></html>" }
        switch shape {
        case "divs": return nest("<div>")
        case "spans in a paragraph": return "<html><body><p>" + String(repeating: "<span>", count: depth) + needle + "</p></body></html>"
        case "lists": return nest("<ul><li>")
        case "blockquotes": return nest("<blockquote>")
        case "tables": return nest("<table><tr><td>")
        default: return "<html><body><p><a href=\"/x\">" + String(repeating: "<span>", count: depth) + needle + "</a></p></body></html>"
        }
    }

    @Test(arguments: shapes, depths)
    func deeplyNestedMarkupNeitherCrashesNorLosesItsText(shape: String, depth: Int) {
        let html = Self.html(shape, depth: depth)
        let text = onSmallStack { markdown(PageExtractor.extract(html: html, finalURL: pageURL)) }
        #expect(text.contains(Self.needle))
    }
}

// MARK: Tables

@Suite struct TableBoundsTests {
    private func render(_ table: String) -> (markdown: String, html: String) {
        let html = "<html><body><article><h1>T</h1><p>\(String(repeating: "Some readable words. ", count: 20))</p>\(table)</article></body></html>"
        return (markdown(PageExtractor.extract(html: html, finalURL: pageURL)), html)
    }

    private func tableLines(_ text: String) -> [String] { text.split(separator: "\n").filter { $0.hasPrefix("|") }.map(String.init) }

    @Test func aRaggedTableDoesNotPadEveryRowToTheWidestOne() {
        let wide = "<tr>" + String(repeating: "<td>x</td>", count: 3000) + "</tr>"
        let narrow = String(repeating: "<tr><td>y</td></tr>", count: 3000)
        let (text, html) = render("<table>\(wide)\(narrow)</table>")
        #expect(text.utf8.count <= html.utf8.count, "output must stay within the input size")
        #expect(text.contains("truncated"))
    }

    @Test func aTableIsCutToTheRowAndColumnCaps() {
        let rows = String(repeating: "<tr>" + String(repeating: "<td>c</td>", count: 50) + "</tr>", count: 400)
        let (text, _) = render("<table>\(rows)</table>")
        let lines = tableLines(text)
        #expect(lines.count <= 200 + 1, "rows plus the separator")
        #expect(lines.allSatisfy { $0.split(separator: "|", omittingEmptySubsequences: false).count - 2 <= 20 })
    }

    @Test func aHugeCellIsCut() {
        let (text, _) = render("<table><tr><td>\(String(repeating: "word ", count: 20_000))</td></tr></table>")
        #expect(tableLines(text).joined().utf8.count < 1000)
    }

    @Test func aSmallTableIsUntouched() {
        let (text, _) = render("<table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td>2</td></tr></table>")
        #expect(text.contains("| A | B |\n| --- | --- |\n| 1 | 2 |"))
        #expect(!text.contains("truncated"))
    }
}

// MARK: Slicer caps

@Suite struct SliceCapTests {
    @Test(arguments: ["T", "é", "😀"])
    func aHugeTitleIsCappedInTheTitleLine(unit: String) {
        let out = sliceText(PageSlicer.slice(page(title: String(repeating: unit, count: 100_000)), .outline))
        let first = out.split(separator: "\n", maxSplits: 1)[0]
        #expect(first.utf8.count <= PageSlicer.maxTitleBytes + PageSlicer.maxURLBytes + 16)
    }

    @Test func aHugeFinalURLIsCappedInTheTitleLine() {
        let long = PageDocument(title: "T", finalURL: "https://a.example/" + String(repeating: "p", count: 50_000),
                                sections: [.init(heading: nil, level: 0, markdown: "body")], links: [])
        let first = sliceText(PageSlicer.slice(long, .outline)).split(separator: "\n", maxSplits: 1)[0]
        #expect(first.utf8.count <= PageSlicer.maxTitleBytes + PageSlicer.maxURLBytes + 16)
    }

    @Test func theTitleTheModelAndTheLogSeeIsTheCappedOne() async throws {
        struct OneBigTitle: WebPageFetching {
            func fetch(_ url: URL) async -> Result<FetchedPage, WebReadError> {
                let body = String(repeating: "A readable sentence about tides. ", count: 20)
                let html = "<html><head><title>\(String(repeating: "T", count: 100_000))</title></head><body><article><p>\(body)</p></article></body></html>"
                return .success(FetchedPage(finalURL: url, kind: .html, text: html, bytes: html.utf8.count))
            }
        }
        struct NoCache: WebPageCaching {
            func get(_ url: String) -> PageDocument? { nil }
            func put(requested: String, document: PageDocument) {}
        }
        let reader = WebPageReader(fetcher: OneBigTitle(), cache: NoCache())
        guard case .page(let text, let title, _, _) = try await reader.read(url: "https://a.example/t", slice: .outline) else {
            Issue.record("not a page"); return
        }
        #expect(title.utf8.count <= PageSlicer.maxTitleBytes)
        #expect(text.split(separator: "\n")[0].utf8.count <= PageSlicer.maxTitleBytes + PageSlicer.maxURLBytes + 16)
    }

    @Test func theLinkTableCapsEachLinkAndItsTotalSize() {
        let links = (0..<60).map { PageDocument.Link(text: String(repeating: "t", count: 5000), url: "https://a.example/" + String(repeating: "u", count: 5000) + "\($0)") }
        let out = sliceText(PageSlicer.slice(page(links: links), .links))
        #expect(out.utf8.count <= PageSlicer.chunkBytes + PageSlicer.maxOverheadBytes)
        #expect(out.split(separator: "\n").allSatisfy { $0.utf8.count <= PageSlicer.maxLinkTextBytes + PageSlicer.maxURLBytes + 16 })
        #expect(out.contains("more"), "links left out are counted")
    }

    @Test func aNormalLinkTableIsListedWhole() {
        let links = (1...40).map { PageDocument.Link(text: "Link \($0)", url: "https://a.example/page/\($0)") }
        let out = sliceText(PageSlicer.slice(page(links: links), .links))
        #expect(out.contains("[40] Link 40 — https://a.example/page/40"))
        #expect(!out.contains("more"))
    }
}

@Suite struct HistoryStubCapTests {
    @Test func aPageTitleInAnOldResultIsCappedInItsStub() {
        let big = String(repeating: "T", count: 50_000)
        let thread = [
            AgentMessage(role: .user, content: [.text("first")]),
            AgentMessage(role: .assistant, content: [.toolUse(id: "r1", name: "read_page", input: try? JSONValue.parse(#"{"url":"https://a.example/p"}"#), rawInput: "{}")]),
            AgentMessage(role: .user, content: [.toolResult(toolUseID: "r1", text: "# \(big) — https://a.example/p\n\nbody", isError: false)]),
            AgentMessage(role: .assistant, content: [.text("ok")]),
            AgentMessage(role: .user, content: [.text("second")]),
        ]
        let compacted = WebHistoryCompactor.compact(thread, before: 4)
        guard case .toolResult(_, let stub, _, _, _) = compacted[2].content[0] else { Issue.record("shape"); return }
        #expect(stub.utf8.count < 1000)
    }
}

// MARK: Query chunking

@Suite struct QueryChunkingTests {
    private func excerpts(_ out: String) -> [String] {
        out.components(separatedBy: "\n\n").dropFirst().map { $0.split(separator: "\n", maxSplits: 1).dropFirst().joined() }
    }

    @Test func textPastTheFirstChunkOfAnOversizedParagraphCanBeFound() {
        let words = (0..<6000).map { $0 == 5500 ? "zebrafish" : "word" }
        let out = sliceText(PageSlicer.slice(page(sections: [words.joined(separator: " ")]), .query("zebrafish")))
        #expect(excerpts(out).joined().contains("zebrafish"), "the excerpt, not just the echoed query, holds the word")
        #expect(out.utf8.count <= PageSlicer.chunkBytes + PageSlicer.maxOverheadBytes)
    }

    @Test func chunksOfALongBlockEndAtSentenceBoundaries() {
        let text = (0..<2000).map { "Tide table entry \($0) notes the harbour level." }.joined(separator: " ")
        let out = sliceText(PageSlicer.slice(page(sections: [text]), .query("2500 1500")))
        #expect(!excerpts(out).isEmpty)
        for excerpt in excerpts(out) {
            #expect(excerpt.hasPrefix("Tide table entry"))
            #expect(excerpt.hasSuffix("level."))
        }
    }

    @Test func aLongBlockWithoutPunctuationIsNeverCutInsideAWord() {
        let text = (0..<5000).map { $0 == 4000 ? "zebrafish" : "wxyz" }.joined(separator: " ")
        let out = sliceText(PageSlicer.slice(page(sections: [text]), .query("zebrafish")))
        for excerpt in excerpts(out) {
            #expect(excerpt.split(separator: " ").allSatisfy { $0 == "wxyz" || $0 == "zebrafish" })
        }
    }

    @Test func aLongBlockOfLinesBreaksAtLineEnds() {
        let text = (0..<3000).map { "line \($0) of the listing" }.joined(separator: "\n")
        let out = sliceText(PageSlicer.slice(page(sections: [text]), .query("2900")))
        #expect(excerpts(out).joined().contains("line 2900 of the listing"))
        for excerpt in excerpts(out) { #expect(excerpt.hasSuffix("listing")) }
    }

    @Test func noChunkIsLargerThanTheChunkCapEvenForOneEndlessWord() {
        let chunks = PageSlicer.chunks(of: page(sections: [String(repeating: "a", count: 200_000)]))
        #expect(chunks.count > 1)
        #expect(chunks.allSatisfy { $0.text.utf8.count <= PageSlicer.chunkBytes })
    }

    @Test(.timeLimit(.minutes(1)))
    func aSingleGraphemeBiggerThanTheChunkCapIsCutAndTheSplitTerminates() {
        let zalgo = "a" + String(repeating: "\u{0301}", count: 5000) // one grapheme of about 10 KB
        let chunks = PageSlicer.chunks(of: page(sections: [zalgo]))
        #expect(chunks.count >= 2)
        #expect(chunks.allSatisfy { $0.text.utf8.count <= PageSlicer.chunkBytes })
        #expect(chunks.map(\.text).joined().unicodeScalars.count == zalgo.unicodeScalars.count, "nothing is lost")
    }

    @Test(.timeLimit(.minutes(1)))
    func zalgoTextInsideProseStillSplitsAtWordBoundaries() {
        let word = "t" + String(repeating: "\u{0301}\u{0328}", count: 40)
        let text = (0..<2000).map { $0 == 1500 ? "zebrafish" : word }.joined(separator: " ")
        let out = sliceText(PageSlicer.slice(page(sections: [text]), .query("zebrafish")))
        #expect(excerpts(out).joined().contains("zebrafish"))
        for excerpt in excerpts(out) { #expect(excerpt.split(separator: " ").allSatisfy { $0 == word[...] || $0 == "zebrafish" }) }
    }

    @Test func manyLongWordsStayWithinTheChunkCap() {
        let paragraphs = (0..<6).map { _ in (0..<100).map { _ in String(repeating: "x", count: 60) }.joined(separator: " ") }
        let chunks = PageSlicer.chunks(of: page(sections: [paragraphs.joined(separator: "\n\n")]))
        #expect(chunks.allSatisfy { $0.text.utf8.count <= PageSlicer.chunkBytes })
    }
}
