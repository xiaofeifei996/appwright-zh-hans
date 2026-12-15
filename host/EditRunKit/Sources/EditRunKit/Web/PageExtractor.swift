import Foundation
import SwiftSoup

/// Turns fetched page text into a `PageDocument`: HTML goes through noise removal, main-content selection and the
/// Markdown renderer; text, Markdown and JSON are only split into sections.
public enum PageExtractor {
    /// Below this many characters of extracted text a page is treated as a JavaScript shell.
    public static let minReadableCharacters = 200
    /// Open tags nested deeper than this never reach the parser (see `MarkupDepthLimiter`).
    static let maxMarkupDepth = 256

    public static func extract(html: String, finalURL: URL) -> PageDocument {
        let fallbackTitle = finalURL.host ?? finalURL.absoluteString
        guard let document = try? SwiftSoup.parse(MarkupDepthLimiter.limit(html, maxDepth: maxMarkupDepth), finalURL.absoluteString) else {
            return PageDocument(title: fallbackTitle, finalURL: finalURL.absoluteString, sections: [], links: [])
        }
        let title = pageTitle(document) ?? fallbackTitle
        MainContent.removeNoise(from: document)
        let rendered = MainContent.render(document, baseURL: finalURL)
        return PageDocument(title: title, finalURL: finalURL.absoluteString, sections: rendered.sections, links: rendered.links)
    }

    /// Text, Markdown and JSON need no parsing. Markdown is split at its ATX headings (never inside a fence).
    public static func plain(_ text: String, kind: PageKind, title: String, finalURL: URL) -> PageDocument {
        let sections = kind == .markdown ? markdownSections(text) : [.init(heading: nil, level: 0, markdown: text.trimmingCharacters(in: .whitespacesAndNewlines))]
        return PageDocument(title: title, finalURL: finalURL.absoluteString, sections: sections.filter { !$0.markdown.isEmpty }, links: [])
    }

    private static func pageTitle(_ document: Document) -> String? {
        let raw = (try? document.title()) ?? ""
        let title = PageMarkdownRenderer.collapse(raw)
        if !title.isEmpty { return title }
        let heading = (try? document.select("h1").first()?.text()).flatMap { $0 }.map(PageMarkdownRenderer.collapse)
        return heading?.isEmpty == false ? heading : nil
    }

    private static func markdownSections(_ text: String) -> [PageDocument.Section] {
        var sections: [PageDocument.Section] = []
        var heading: String?, level = 0
        var lines: [String] = []
        var inFence = false
        func flush() {
            let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { sections.append(.init(heading: heading, level: level, markdown: body)) }
            lines = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inFence.toggle() }
            if !inFence, let parsed = atxHeading(line) {
                flush()
                heading = parsed.text; level = parsed.level
            }
            lines.append(line)
        }
        flush()
        return sections
    }

    private static func atxHeading(_ line: String) -> (level: Int, text: String)? {
        let hashes = line.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count), line.dropFirst(hashes.count).first == " " else { return nil }
        let text = line.dropFirst(hashes.count).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (hashes.count, text)
    }
}
