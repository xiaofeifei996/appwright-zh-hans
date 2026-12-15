import Foundation
import SwiftSoup

/// Renders a content subtree as compact Markdown sections: headings, paragraphs, lists, fenced code and pipe tables.
/// Links become `[text][n]` against one numbered table, images become their alt text, and no URL appears inline.
struct PageMarkdownRenderer {
    private enum Block {
        case heading(level: Int, text: String)
        case body(String)
    }

    private static let blockTags: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "dd", "details", "dialog", "div", "dl", "dt", "fieldset", "figcaption",
        "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hgroup", "hr", "li", "main", "nav", "ol", "p",
        "pre", "section", "summary", "table", "ul",
    ]
    private static let skippedInline: Set<String> = ["button", "input", "select", "textarea", "script", "style"]
    private static let maxLinkTextLength = 80
    /// Elements nested deeper than this are flattened to their text instead of walked, so a hostile page can't
    /// overflow the stack of the thread rendering it. 128 leaves the walk about twice the headroom it needs on a 512 KB
    /// pool-thread stack in a debug build; real pages stay well under it.
    static let maxNesting = 128
    static let maxTableColumns = 20
    static let maxTableRows = 200
    static let maxCellCharacters = 200

    private let baseURL: URL
    private var blocks: [Block] = []
    private var links: [PageDocument.Link] = []
    private var linkNumbers: [String: Int] = [:]
    private var numbersLinks = true
    private var nesting = 0

    private init(baseURL: URL) { self.baseURL = baseURL }

    static func render(_ root: Element, baseURL: URL) -> (sections: [PageDocument.Section], links: [PageDocument.Link]) {
        var renderer = PageMarkdownRenderer(baseURL: baseURL)
        renderer.walkChildren(of: root)
        return (renderer.sections(), renderer.links)
    }

    /// The element's text, collapsed. SwiftSoup gathers it without recursion, so it is safe at any depth.
    private static func flattenedText(_ element: Element) -> String { collapse((try? element.text()) ?? "") }

    static func collapse(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    // MARK: Sections

    private func sections() -> [PageDocument.Section] {
        var result: [PageDocument.Section] = []
        var heading: (level: Int, text: String)?
        var parts: [String] = []
        func flush() {
            let markdown = parts.joined(separator: "\n\n")
            if !markdown.isEmpty { result.append(.init(heading: heading?.text, level: heading?.level ?? 0, markdown: markdown)) }
            parts = []
        }
        for block in blocks {
            switch block {
            case .heading(let level, let text):
                flush()
                heading = (level, text)
                parts = [String(repeating: "#", count: level) + " " + text]
            case .body(let text):
                parts.append(text)
            }
        }
        flush()
        return result
    }

    // MARK: Blocks

    private mutating func walkChildren(of element: Element) {
        guard nesting < Self.maxNesting else {
            let text = Self.flattenedText(element)
            if !text.isEmpty { blocks.append(.body(text)) }
            return
        }
        nesting += 1
        defer { nesting -= 1 }
        var inline = ""
        for node in element.getChildNodes() {
            if let child = node as? Element, Self.blockTags.contains(child.tagNameNormal()) {
                flush(&inline)
                block(child)
            } else {
                inline += inlineText(node)
            }
        }
        flush(&inline)
    }

    private mutating func flush(_ inline: inout String) {
        let text = Self.collapse(inline)
        inline = ""
        if !text.isEmpty { blocks.append(.body(text)) }
    }

    private mutating func block(_ element: Element) {
        switch element.tagNameNormal() {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let level = Int(element.tagNameNormal().dropFirst()) ?? 2
            let text = withoutLinkNumbers { Self.collapse($0.inlineChildren(of: element)) }
            if !text.isEmpty { blocks.append(.heading(level: level, text: text)) }
        case "pre":
            if let code = codeBlock(element) { blocks.append(.body(code)) }
        case "ul", "ol":
            let lines = list(element, depth: 0)
            if !lines.isEmpty { blocks.append(.body(lines.joined(separator: "\n"))) }
        case "table":
            if let table = table(element) { blocks.append(.body(table)) }
        case "blockquote":
            let start = blocks.count
            walkChildren(of: element)
            for index in start..<blocks.count {
                if case .body(let text) = blocks[index] {
                    blocks[index] = .body(text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n"))
                }
            }
        case "hr":
            break
        default:
            walkChildren(of: element)
        }
    }

    private func codeBlock(_ pre: Element) -> String? {
        let code = (try? pre.select("code").first()) ?? nil
        let text = ((try? (code ?? pre).text(trimAndNormaliseWhitespace: false)) ?? "")
            .trimmingCharacters(in: .newlines)
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let language = ((try? code?.className()) ?? "").split(separator: " ").compactMap { name -> String? in
            for prefix in ["language-", "lang-"] where name.hasPrefix(prefix) { return String(name.dropFirst(prefix.count)) }
            return nil
        }.first ?? ""
        let fence = text.contains("```") ? "~~~~" : "```"
        return "\(fence)\(language)\n\(text)\n\(fence)"
    }

    private mutating func list(_ element: Element, depth: Int) -> [String] {
        guard nesting < Self.maxNesting else {
            let text = Self.flattenedText(element)
            return text.isEmpty ? [] : [String(repeating: "  ", count: min(depth, 6)) + "- " + text]
        }
        nesting += 1
        defer { nesting -= 1 }
        let ordered = element.tagNameNormal() == "ol"
        var number = 1
        var lines: [String] = []
        for item in element.children().array() where item.tagNameNormal() == "li" {
            var text = ""
            var nested: [String] = []
            for node in item.getChildNodes() {
                if let child = node as? Element, child.tagNameNormal() == "ul" || child.tagNameNormal() == "ol" {
                    nested += list(child, depth: depth + 1)
                } else {
                    text += inlineText(node)
                }
            }
            let line = Self.collapse(text)
            guard !line.isEmpty || !nested.isEmpty else { continue }
            let marker = ordered ? "\(number)." : "-"
            lines.append(String(repeating: "  ", count: min(depth, 6)) + marker + " " + line)
            lines += nested
            number += 1
        }
        return lines
    }

    /// A pipe table cut to `maxTableColumns` x `maxTableRows` with cells of at most `maxCellCharacters`, so the output
    /// stays bounded by the input however ragged or wide the table is.
    private mutating func table(_ element: Element) -> String? {
        var rows: [[String]] = []
        var totalRows = 0
        var widest = 0
        for row in (try? element.select("tr").array()) ?? [] {
            let cells = row.children().array().filter { ["td", "th"].contains($0.tagNameNormal()) }
            guard !cells.isEmpty else { continue }
            totalRows += 1
            widest = max(widest, cells.count)
            guard rows.count < Self.maxTableRows else { continue }
            rows.append(cells.prefix(Self.maxTableColumns).map { cell in
                Self.cappedCell(Self.collapse(inlineChildren(of: cell))).replacingOccurrences(of: "|", with: "\\|")
            })
        }
        let width = min(widest, Self.maxTableColumns)
        guard width > 0 else { return nil }
        let padded = rows.map { $0 + [String](repeating: "", count: width - $0.count) }
        func line(_ cells: [String]) -> String { "| " + cells.joined(separator: " | ") + " |" }
        let separator = line([String](repeating: "---", count: width))
        var lines = [line(padded[0]), separator] + padded.dropFirst().map(line)
        if totalRows > rows.count || widest > width {
            lines.append("(table truncated: \(totalRows) rows by \(widest) columns; showing \(rows.count) by \(width))")
        }
        return lines.joined(separator: "\n")
    }

    private static func cappedCell(_ text: String) -> String {
        text.count > maxCellCharacters ? String(text.prefix(maxCellCharacters - 1)) + "…" : text
    }

    // MARK: Inline

    private mutating func withoutLinkNumbers<T>(_ body: (inout PageMarkdownRenderer) -> T) -> T {
        let saved = numbersLinks
        numbersLinks = false
        defer { numbersLinks = saved }
        return body(&self)
    }

    private mutating func inlineChildren(of element: Element) -> String {
        guard nesting < Self.maxNesting else { return Self.flattenedText(element) }
        nesting += 1
        defer { nesting -= 1 }
        return element.getChildNodes().reduce(into: "") { $0 += inlineText($1) }
    }

    private mutating func inlineText(_ node: Node) -> String {
        if let text = node as? TextNode { return Self.collapseKeepingEdges(text.getWholeText()) }
        guard let element = node as? Element else { return "" }
        let tag = element.tagNameNormal()
        if Self.skippedInline.contains(tag) { return "" }
        switch tag {
        case "br": return " "
        case "img":
            let alt = Self.collapse((try? element.attr("alt")) ?? "")
            return alt.isEmpty ? "" : "(image: \(alt))"
        case "code":
            let text = (try? element.text()) ?? ""
            return text.isEmpty ? "" : "`\(text)`"
        case "a":
            return link(element)
        default:
            // Block elements nested in inline context (a card wrapped in a link) flatten, spaced so words don't fuse.
            let inner = inlineChildren(of: element)
            return Self.blockTags.contains(tag) ? " " + inner + " " : inner
        }
    }

    private mutating func link(_ element: Element) -> String {
        let inner = numbersLinks ? withoutLinkNumbers { $0.inlineChildren(of: element) } : inlineChildren(of: element)
        let text = Self.collapse(inner)
        guard numbersLinks, !text.isEmpty, let url = resolvedHref(element) else { return inner }
        let number: Int
        if let known = linkNumbers[url] {
            number = known
        } else {
            links.append(.init(text: String(text.prefix(Self.maxLinkTextLength)), url: url))
            number = links.count
            linkNumbers[url] = number
        }
        let lead = inner.first?.isWhitespace == true ? " " : ""
        let trail = inner.last?.isWhitespace == true ? " " : ""
        return "\(lead)[\(text)][\(number)]\(trail)"
    }

    /// An absolute http(s) URL without its fragment, or nil for same-page anchors, `mailto:`, `javascript:` and the like.
    private func resolvedHref(_ element: Element) -> String? {
        let href = ((try? element.attr("href")) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !href.isEmpty, !href.hasPrefix("#"), var components = URLComponents(string: href).flatMap({ $0.url }).flatMap({ _ in URL(string: href, relativeTo: baseURL) })
            .flatMap({ URLComponents(url: $0.absoluteURL, resolvingAgainstBaseURL: true) }) else { return nil }
        guard let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https", components.host != nil else { return nil }
        components.fragment = nil
        return components.string
    }

    private static func collapseKeepingEdges(_ text: String) -> String {
        let collapsed = collapse(text)
        guard !collapsed.isEmpty else { return text.contains(where: \.isWhitespace) ? " " : "" }
        let lead = text.first?.isWhitespace == true ? " " : ""
        let trail = text.last?.isWhitespace == true ? " " : ""
        return lead + collapsed + trail
    }
}
