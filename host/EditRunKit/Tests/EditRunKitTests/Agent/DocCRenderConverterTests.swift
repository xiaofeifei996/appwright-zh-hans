import Testing
import Foundation
@testable import EditRunKit

private func doccFixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/DocC"))
    return try Data(contentsOf: url)
}

struct DocCRenderConverterTests {
    @Test func symbolPageRendersInOrderWithoutMedia() throws {
        let page = try DocCRenderConverter.convert(doccFixture("symbol"), path: "documentation/fakekit/widget")
        #expect(page.title == "Widget")
        #expect(page.label == "FakeKit › Widget")
        let text = page.text
        #expect(text.hasPrefix("# Widget — Structure\npath: documentation/fakekit/widget\n"))
        let order = ["A made-up thing", "Declaration:", "Availability:", "## Overview", "## Topics", "## See also"]
            .map { text.range(of: $0)?.lowerBound }
        #expect(order.allSatisfy { $0 != nil })
        #expect(order.compactMap { $0 } == order.compactMap { $0 }.sorted())
        #expect(text.contains("struct Widget"))
        #expect(text.contains("Availability: iOS 13.0+, macOS 10.15+ (deprecated), visionOS 1.0+ (beta)"))
        #expect(text.contains("Create a widget with `Widget()` and place it in a Gadget."))
        #expect(text.contains("- Fast. Spins quickly."))
        #expect(text.contains("- Quiet. Hums softly."))
        #expect(text.contains("```swift\nWidget()\n    .spin()\n```"))
        #expect(text.contains("Inside unknown."))
        #expect(text.contains("- init(size:) — documentation/fakekit/widget/init(size:)"))
        #expect(text.contains("- Gizmo — documentation/fakekit/gizmo"))
        #expect(!text.contains("widget-hero") && !text.contains("widget.mp4") && !text.contains("Mentioned"))
    }

    @Test func articlePageRendersAsideTableListsAndReferenceTitles() throws {
        let page = try DocCRenderConverter.convert(doccFixture("article"), path: "design/human-interface-guidelines/chips")
        #expect(page.label == "HIG › Chips")
        #expect(page.text.contains("## Best practices"))
        #expect(page.text.contains("Prefer badges for counts."))
        #expect(page.text.contains("Note: Keep labels short."))
        #expect(page.text.contains("### Sizes"))
        #expect(page.text.contains("Size | Use\nSmall | Dense lists"))
        #expect(page.text.contains("1. Pick a size.\n2. Pick a color."))
        #expect(!page.text.contains("chips.png"))
    }

    @Test func minimalPageHasNoEmptySections() throws {
        let page = try DocCRenderConverter.convert(doccFixture("minimal"), path: "documentation/x/bare")
        #expect(page.text == "# Bare\npath: documentation/x/bare")
        #expect(page.label == "Bare")
    }

    @Test func emitsNoURLsOutsideAppleDocsPaths() throws {
        let text = try DocCRenderConverter.convert(doccFixture("symbol"), path: "documentation/fakekit/widget").text
        #expect(!text.contains("http"))
        #expect(!text.contains("evil.example"))
        // The link-type reference is shown by title only.
        #expect(text.contains("Totally Safe Link"))
        // Every "— path" link points into the docs trees.
        for line in text.split(separator: "\n") where line.hasPrefix("- ") && line.contains(" — ") {
            let path = line.components(separatedBy: " — ").last ?? ""
            #expect(path.hasPrefix("documentation/") || path.hasPrefix("design/"))
        }
    }

    @Test func oversizedPageStaysWithinCapKeepsLinksAndNotesTruncation() throws {
        let paragraphs = (0..<400).map { i in
            ["type": "paragraph", "inlineContent": [["type": "text", "text": "Filler sentence number \(i) that pads the page out."]]] as [String: Any]
        }
        let json: [String: Any] = [
            "metadata": ["title": "Huge"],
            "primaryContentSections": [["kind": "content", "content": paragraphs]],
            "topicSections": [["title": "More", "identifiers": ["doc://x/documentation/k/a"]]],
            "references": ["doc://x/documentation/k/a": ["type": "topic", "title": "Alpha", "url": "/documentation/k/alpha"]],
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        let text = try DocCRenderConverter.convert(data, path: "documentation/k/huge").text
        #expect(text.utf8.count <= DocCRenderConverter.maxBytes)
        #expect(text.contains(DocCRenderConverter.truncationNote))
        #expect(text.contains("- Alpha — documentation/k/alpha"))
        #expect(text.contains("Filler sentence number 0 "))
    }

    @Test func capsLinkCountAndCodeListingLength() throws {
        let ids = (0..<60).map { "doc://x/documentation/k/n\($0)" }
        let refs = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, ["type": "topic", "title": "N\($0)", "url": "/documentation/k/n\($0)"]) })
        let code = (0..<30).map { "line\($0)" }
        let json: [String: Any] = [
            "metadata": ["title": "Many"],
            "primaryContentSections": [["kind": "content", "content": [["type": "codeListing", "code": code]]]],
            "topicSections": [["title": "T", "identifiers": ids]],
            "references": refs,
        ]
        let text = try DocCRenderConverter.convert(JSONSerialization.data(withJSONObject: json), path: "documentation/k/many").text
        #expect(text.components(separatedBy: " — documentation/k/n").count - 1 == DocCRenderConverter.maxLinks)
        #expect(text.contains("line19") && !text.contains("line20"))
    }

    @Test func rejectsNonJSONAndMissingTitle() {
        #expect(throws: DocCRenderConverter.ConversionError.self) { try DocCRenderConverter.convert(Data("<html>".utf8), path: "documentation/x") }
        #expect(throws: DocCRenderConverter.ConversionError.self) { try DocCRenderConverter.convert(Data("{\"metadata\":{}}".utf8), path: "documentation/x") }
    }

    private func convertTitle(_ title: String, abstract: String = "", extra: [String: Any] = [:]) throws -> DocsPage {
        var json: [String: Any] = ["metadata": ["title": title]]
        if !abstract.isEmpty { json["abstract"] = [["type": "text", "text": abstract]] }
        json.merge(extra) { $1 }
        return try DocCRenderConverter.convert(JSONSerialization.data(withJSONObject: json), path: "documentation/k/x")
    }

    @Test func foreignURLsAreNeutralisedEverywhere() throws {
        let hostile = "https://evil.example/a?q=1 HTTP://Evil.example/b https://developer.apple.com.evil.example/c https://developer.apple.com@evil.example/d"
        let json: [String: Any] = [
            "metadata": ["title": "T \(hostile)", "roleHeading": "R \(hostile)"],
            "abstract": [["type": "text", "text": hostile]],
            "primaryContentSections": [["kind": "content", "content": [
                ["type": "paragraph", "inlineContent": [["type": "text", "text": hostile],
                    ["type": "reference", "identifier": "r", "overridingTitle": hostile]]],
                ["type": "codeListing", "code": [hostile]],
            ]]],
            "topicSections": [["title": "S", "identifiers": ["t"]]],
            "references": ["t": ["type": "topic", "title": hostile, "url": "/documentation/k/t"]],
        ]
        let page = try DocCRenderConverter.convert(JSONSerialization.data(withJSONObject: json), path: "documentation/k/x")
        for text in [page.text, page.title, page.label] {
            #expect(!text.lowercased().contains("evil.example"))
            #expect(text.contains("[link removed]"))
        }
    }

    @Test func everyURLIsRemovedIncludingAppleAndPunctuationTricks() throws {
        let cases = [
            "https://developer.apple.com)@evil.example/path",
            "https://developer.apple.com/design/human-interface-guidelines/buttons",
            "(see https://developer.apple.com/x), then \"https://evil.example/a\"; <http://evil.example>.",
            "[a](https://evil.example/b)https://evil.example/c",
            "HTTPS://EVIL.example/d",
        ]
        for input in cases {
            let page = try convertTitle("T \(input)", abstract: input)
            for text in [page.text, page.title, page.label] {
                #expect(!text.contains("://"))
                #expect(!text.lowercased().contains("evil.example"))
                #expect(!text.contains("developer.apple.com"))
                #expect(text.contains("[link removed]"))
            }
        }
    }

    @Test func hugeHeaderFieldsStayWithinTheCap() throws {
        let page = try convertTitle(String(repeating: "T", count: 20_000), abstract: String(repeating: "é", count: 20_000))
        #expect(page.text.utf8.count <= DocCRenderConverter.maxBytes)
        #expect(page.title.utf8.count <= DocCRenderConverter.maxTitleBytes)
        #expect(page.label.utf8.count <= DocCRenderConverter.maxTitleBytes + 64)
        #expect(page.text.hasPrefix("# TTT"))
    }

    @Test func hugeLinkTitlesStayWithinTheCap() throws {
        let ids = (0..<40).map { "id\($0)" }
        let refs = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, ["type": "topic", "title": String(repeating: "L", count: 5_000), "url": "/documentation/k/n\($0)"]) })
        let page = try convertTitle("T", extra: ["topicSections": [["title": "T", "identifiers": ids]], "references": refs])
        #expect(page.text.utf8.count <= DocCRenderConverter.maxBytes)
    }

    @Test func inputOverTheCapIsRejected() {
        let big = Data(repeating: 0x20, count: DocCRenderConverter.maxInputBytes + 1)
        #expect(throws: DocCRenderConverter.ConversionError.tooLarge) { try DocCRenderConverter.convert(big, path: "documentation/x") }
    }
}
