import Foundation
import SwiftSoup

/// Noise removal and main-content selection over a parsed page.
enum MainContent {
    private static let alwaysNoise = "script, style, noscript, template, svg, iframe, nav, aside, footer, form, button, select, textarea, input, "
        + "[hidden], [aria-hidden=true], [role=navigation], [role=banner], [role=contentinfo], [role=dialog]"

    /// Class and id words that mark boilerplate. An element that also carries a `protect` word is kept.
    private static let unlikely: Set<String> = [
        "cookie", "cookies", "consent", "gdpr", "newsletter", "share", "sharing", "social", "related", "comment", "comments",
        "sponsor", "sponsored", "advert", "advertisement", "ad", "ads", "promo", "subscribe", "popup", "modal", "breadcrumb",
        "breadcrumbs", "pagination", "sidebar", "menu", "toc",
    ]
    private static let protect: Set<String> = ["content", "article", "main", "body", "post", "entry", "story", "text"]

    static func removeNoise(from document: Document) {
        _ = try? document.select(alwaysNoise).remove()
        // A header inside an article carries its title and byline; elsewhere it is site chrome.
        for header in (try? document.select("header").array()) ?? [] where !isInside(header, tags: ["article", "main"]) {
            _ = try? header.remove()
        }
        for element in (try? document.select("[style]").array()) ?? [] where hasHiddenStyle(element) {
            _ = try? element.remove()
        }
        for element in (try? document.getAllElements().array()) ?? [] where isUnlikely(element) {
            _ = try? element.remove()
        }
    }

    static func render(_ document: Document, baseURL: URL) -> (sections: [PageDocument.Section], links: [PageDocument.Link]) {
        guard let body = document.body() else { return ([], []) }
        let root = pickRoot(in: body)
        let first = PageMarkdownRenderer.render(root, baseURL: baseURL)
        // A bad pick (a small card, a stray article) shouldn't hide a page that renders fine as a whole.
        if root !== body, characters(first.sections) < PageExtractor.minReadableCharacters {
            let whole = PageMarkdownRenderer.render(body, baseURL: baseURL)
            if characters(whole.sections) > characters(first.sections) { return whole }
        }
        return first
    }

    private static func characters(_ sections: [PageDocument.Section]) -> Int { sections.reduce(0) { $0 + $1.markdown.count } }

    // MARK: Root selection

    private static func pickRoot(in body: Element) -> Element {
        let articles = ((try? body.select("article").array()) ?? []).filter { textLength($0) >= PageExtractor.minReadableCharacters }
        // Two or more substantial articles is a feed or a card list, not one story.
        if articles.count == 1 { return articles[0] }
        if articles.isEmpty, let main = ((try? body.select("main, [role=main]").array()) ?? []).first(where: { textLength($0) >= PageExtractor.minReadableCharacters }) {
            return main
        }
        if articles.count > 1, let main = ((try? body.select("main, [role=main]").array()) ?? []).first(where: { textLength($0) >= PageExtractor.minReadableCharacters }) {
            return main
        }
        if let dense = densest(in: body) {
            pruneLinkHeavyBlocks(in: dense)
            return dense
        }
        return body
    }

    /// Readability's idea: paragraphs score by length and commas, the score flows to the parent and half to the grandparent,
    /// and link-heavy containers are discounted.
    private static func densest(in body: Element) -> Element? {
        var scores: [ObjectIdentifier: (element: Element, score: Double)] = [:]
        func add(_ element: Element?, _ amount: Double) {
            guard let element, element !== body.parent() else { return }
            let key = ObjectIdentifier(element)
            scores[key] = (element, (scores[key]?.score ?? 0) + amount)
        }
        for paragraph in (try? body.select("p, pre, td").array()) ?? [] {
            let text = (try? paragraph.text()) ?? ""
            guard text.count >= 25 else { continue }
            let score = 1 + Double(text.filter { $0 == "," }.count) + min(Double(text.count) / 100, 3)
            add(paragraph.parent(), score)
            add(paragraph.parent()?.parent(), score / 2)
        }
        let best = scores.values.max { lhs, rhs in
            lhs.score * (1 - linkDensity(lhs.element)) < rhs.score * (1 - linkDensity(rhs.element))
        }
        return best?.element
    }

    private static func pruneLinkHeavyBlocks(in root: Element) {
        for block in (try? root.select("ul, ol, div, table, section").array()) ?? [] where block !== root {
            let length = textLength(block)
            if length > 0, length < 800, linkDensity(block) > 0.6 { _ = try? block.remove() }
        }
    }

    // MARK: Helpers

    private static func textLength(_ element: Element) -> Int { ((try? element.text()) ?? "").count }

    private static func linkDensity(_ element: Element) -> Double {
        let total = textLength(element)
        guard total > 0 else { return 0 }
        let linked = ((try? element.select("a").array()) ?? []).reduce(0) { $0 + textLength($1) }
        return min(1, Double(linked) / Double(total))
    }

    private static func isInside(_ element: Element, tags: Set<String>) -> Bool {
        var current = element.parent()
        while let node = current {
            if tags.contains(node.tagNameNormal()) { return true }
            current = node.parent()
        }
        return false
    }

    private static func hasHiddenStyle(_ element: Element) -> Bool {
        let style = ((try? element.attr("style")) ?? "").lowercased().filter { !$0.isWhitespace }
        return style.contains("display:none") || style.contains("visibility:hidden")
    }

    private static func isUnlikely(_ element: Element) -> Bool {
        let tag = element.tagNameNormal()
        if tag == "html" || tag == "body" || tag == "article" || tag == "main" { return false }
        let words = identifierWords(element)
        guard !words.isDisjoint(with: unlikely), words.isDisjoint(with: protect) else { return false }
        // Never drop a wrapper that holds the page's own content.
        return ((try? element.select("article, main, [role=main], h1").first()) ?? nil) == nil
    }

    private static func identifierWords(_ element: Element) -> Set<String> {
        let raw = ((try? element.attr("class")) ?? "") + " " + ((try? element.attr("id")) ?? "")
        return Set(raw.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }
}
