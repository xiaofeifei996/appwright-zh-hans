import Foundation

/// A fetched docs page, converted to compact text for the model.
public struct DocsPage: Codable, Equatable, Sendable {
    public let title: String
    /// Short log label, e.g. "SwiftUI › Button".
    public let label: String
    public let text: String
    public init(title: String, label: String, text: String) {
        self.title = title; self.label = label; self.text = text
    }
}

/// Turns DocC render JSON (the data behind developer.apple.com/documentation and /design) into compact text.
/// The JSON is untrusted: unknown nodes are walked for text, media is dropped, `link` references show a title only,
/// and the only locations emitted are docs-tree paths taken from topic references.
public enum DocCRenderConverter {
    public static let maxBytes = 12_288
    public static let maxLinks = 40
    public static let maxCodeLines = 20
    public static let maxInputBytes = AppleDocsLookup.maxResponseBytes
    public static let maxTitleBytes = 200
    static let maxHeaderLineBytes = 1_000
    public static let truncationNote = "[Truncated: page is longer. Follow a link above or below for detail.]"

    public enum ConversionError: Error, Equatable { case notJSON, missingTitle, tooLarge }

    public static func convert(_ data: Data, path: String) throws -> DocsPage {
        guard data.count <= maxInputBytes else { throw ConversionError.tooLarge }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ConversionError.notJSON }
        guard let metadata = root["metadata"] as? [String: Any],
              let rawTitle = (metadata["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTitle.isEmpty
        else { throw ConversionError.missingTitle }
        let title = sanitize(rawTitle, maxBytes: maxTitleBytes)
        let references = root["references"] as? [String: [String: Any]] ?? [:]
        let renderer = Renderer(references: references)

        let head = header(root: root, metadata: metadata, title: title, path: path, renderer: renderer)
        let links = linkLines(root: root, references: references)
        let discussion = contentSections(root).flatMap { renderer.blocks($0) }
        let text = assemble(head: head.map(cleanLine(maxHeaderLineBytes)),
                            discussion: discussion.map(cleanLine(nil)), links: links.map(cleanLine(maxTitleBytes * 2)))
        return DocsPage(title: title, label: sanitize(label(metadata: metadata, title: title, path: path), maxBytes: maxTitleBytes + 64), text: text)
    }

    // MARK: Header

    private static func label(metadata: [String: Any], title: String, path: String) -> String {
        if path.hasPrefix("design/") { return "HIG › \(title)" }
        let module = ((metadata["modules"] as? [[String: Any]])?.first?["name"] as? String) ?? ""
        return module.isEmpty ? title : "\(module) › \(title)"
    }

    private static func header(root: [String: Any], metadata: [String: Any], title: String, path: String, renderer: Renderer) -> [String] {
        var lines = [metadata["roleHeading"].flatMap { $0 as? String }.map { "# \(title) — \($0)" } ?? "# \(title)", "path: \(path)"]
        let abstract = renderer.inline(root["abstract"])
        if !abstract.isEmpty { lines.append(abstract) }
        if let declaration = declaration(root) { lines.append("Declaration: \(declaration)") }
        if let availability = availability(metadata) { lines.append("Availability: \(availability)") }
        return lines
    }

    private static func declaration(_ root: [String: Any]) -> String? {
        let sections = root["primaryContentSections"] as? [[String: Any]] ?? []
        let first = sections.first { $0["kind"] as? String == "declarations" }
            .flatMap { ($0["declarations"] as? [[String: Any]])?.first }
        let tokens = (first?["tokens"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
        let trimmed = tokens.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func availability(_ metadata: [String: Any]) -> String? {
        let items: [String] = (metadata["platforms"] as? [[String: Any]] ?? []).compactMap { platform in
            guard let name = platform["name"] as? String else { return nil }
            var item = name
            if let introduced = platform["introducedAt"] as? String { item += " \(introduced)+" }
            if platform["deprecated"] as? Bool == true { item += " (deprecated)" }
            if platform["beta"] as? Bool == true { item += " (beta)" }
            return item
        }
        return items.isEmpty ? nil : items.joined(separator: ", ")
    }

    private static func contentSections(_ root: [String: Any]) -> [[Any]] {
        (root["primaryContentSections"] as? [[String: Any]] ?? [])
            .filter { $0["kind"] as? String == "content" }
            .compactMap { $0["content"] as? [Any] }
    }

    // MARK: Links

    private static func linkLines(root: [String: Any], references: [String: [String: Any]]) -> [String] {
        let sections = (root["topicSections"] as? [[String: Any]] ?? []).map { ("## Topics", $0) }
            + (root["seeAlsoSections"] as? [[String: Any]] ?? []).map { ("## See also", $0) }
        var remaining = maxLinks
        var lines: [String] = []
        for heading in ["## Topics", "## See also"] {
            let entries = sections.filter { $0.0 == heading }
                .flatMap { $0.1["identifiers"] as? [String] ?? [] }
                .compactMap { linkLine(references[$0]) }
                .prefix(remaining)
            guard !entries.isEmpty else { continue }
            remaining -= entries.count
            lines += [heading] + entries
        }
        return lines
    }

    /// Only `topic` references with a docs-tree url become links; everything else is skipped.
    private static func linkLine(_ reference: [String: Any]?) -> String? {
        guard let reference, reference["type"] as? String == "topic",
              let title = reference["title"] as? String, let url = reference["url"] as? String,
              let path = docsPath(fromReferenceURL: url) else { return nil }
        return "- \(oneLine(title)) — \(path)"
    }

    static func docsPath(fromReferenceURL url: String) -> String? {
        let trimmed = url.hasPrefix("/") ? String(url.dropFirst()) : url
        guard case .success(let path) = DocsPath.validate(trimmed) else { return nil }
        return path
    }

    // MARK: Assembly and cap

    private static func assemble(head: [String], discussion: [String], links: [String]) -> String {
        let full = (head + discussion + links).joined(separator: "\n")
        if full.utf8.count <= maxBytes { return full }
        return enforceCap(truncated(head: head, discussion: discussion, links: links))
    }

    /// Last resort so the whole output is within the cap whatever the parts were.
    private static func enforceCap(_ text: String) -> String {
        text.utf8.count <= maxBytes ? text : truncate(text, maxBytes: maxBytes)
    }

    private static func truncated(head: [String], discussion: [String], links: [String]) -> String {

        let overhead = "\n\n".utf8.count + truncationNote.utf8.count
        var keptLinks = links
        func size(_ lines: [String]) -> Int { lines.reduce(0) { $0 + $1.utf8.count + 1 } }
        // If the header and links alone overflow, drop trailing links until there is room for the note.
        while size(head + keptLinks) + overhead > maxBytes, !keptLinks.isEmpty { keptLinks.removeLast() }
        var budget = maxBytes - size(head + keptLinks) - overhead
        var kept: [String] = []
        for line in discussion {
            let cost = line.utf8.count + 1
            if cost > budget { break }
            kept.append(line); budget -= cost
        }
        return (head + kept + [truncationNote] + keptLinks).joined(separator: "\n")
    }

    // MARK: Sanitising untrusted text

    /// Any http(s) URL runs to the next whitespace, so no punctuation trick can end the match early.
    private static let urlPattern = try! NSRegularExpression(pattern: #"https?://\S*"#, options: .caseInsensitive)

    /// Replaces every http(s) URL, whatever its host. Apple pages are already given as docs paths.
    static func neutraliseURLs(_ s: String) -> String {
        guard s.range(of: "://") != nil else { return s }
        return urlPattern.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "[link removed]")
    }

    static func truncate(_ s: String, maxBytes: Int) -> String {
        guard s.utf8.count > maxBytes else { return s }
        var out = ""
        var used = "…".utf8.count
        for ch in s {
            used += String(ch).utf8.count
            if used > maxBytes { break }
            out.append(ch)
        }
        return out + "…"
    }

    static func sanitize(_ s: String, maxBytes: Int) -> String { truncate(neutraliseURLs(oneLine(s)), maxBytes: maxBytes) }

    /// Neutralises URLs, then bounds the line (the discussion has no per-line bound; the whole-page cap covers it).
    private static func cleanLine(_ maxBytes: Int?) -> (String) -> String {
        { line in
            let clean = neutraliseURLs(line)
            return maxBytes.map { truncate(clean, maxBytes: $0) } ?? clean
        }
    }

    static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    // MARK: Node rendering

    struct Renderer {
        let references: [String: [String: Any]]

        func inline(_ node: Any?) -> String {
            guard let nodes = node as? [Any] else { return "" }
            return DocCRenderConverter.oneLine(nodes.map(inlineNode).joined())
        }

        private func inlineNode(_ node: Any) -> String {
            guard let dict = node as? [String: Any], let type = dict["type"] as? String else { return "" }
            switch type {
            case "text": return dict["text"] as? String ?? ""
            case "codeVoice": return "`\(dict["code"] as? String ?? "")`"
            case "reference": return referenceTitle(dict)
            case "image", "video": return ""
            default: return (dict["inlineContent"] as? [Any] ?? []).map(inlineNode).joined()
            }
        }

        /// A reference node shows a title only, never its target.
        private func referenceTitle(_ node: [String: Any]) -> String {
            if let override = node["overridingTitle"] as? String { return override }
            let id = node["identifier"] as? String ?? ""
            if let title = references[id]?["title"] as? String { return title }
            let last = id.split(separator: "/").last.map(String.init) ?? ""
            return last.contains(":") || last.isEmpty ? "" : last
        }

        func blocks(_ nodes: [Any]) -> [String] { nodes.flatMap(block) }

        private func block(_ node: Any) -> [String] {
            guard let dict = node as? [String: Any], let type = dict["type"] as? String else { return [] }
            switch type {
            case "heading":
                let level = dict["level"] as? Int ?? 2
                let text = DocCRenderConverter.oneLine(dict["text"] as? String ?? "")
                return text.isEmpty ? [] : [String(repeating: "#", count: level <= 2 ? 2 : 3) + " " + text]
            case "paragraph":
                let text = inline(dict["inlineContent"])
                return text.isEmpty ? [] : [text]
            case "unorderedList": return list(dict) { _ in "- " }
            case "orderedList": return list(dict) { "\($0 + 1). " }
            case "codeListing": return codeListing(dict)
            case "aside":
                let text = blocks(dict["content"] as? [Any] ?? []).joined(separator: " ")
                let name = (dict["name"] as? String) ?? (dict["style"] as? String)?.capitalized ?? "Note"
                return text.isEmpty ? [] : ["\(name): \(text)"]
            case "table":
                return (dict["rows"] as? [[Any]] ?? []).compactMap { row in
                    let line = row.map { cell in blocks(cell as? [Any] ?? []).joined(separator: " ") }.joined(separator: " | ")
                    return line.replacingOccurrences(of: "|", with: "").trimmingCharacters(in: .whitespaces).isEmpty ? nil : line
                }
            case "image", "video": return []
            default:
                // Unknown or layout node (row, tabNavigator, small…): keep any text inside.
                let columns = (dict["columns"] as? [[String: Any]] ?? []).flatMap { blocks($0["content"] as? [Any] ?? []) }
                return blocks(dict["content"] as? [Any] ?? []) + columns
            }
        }

        private func list(_ dict: [String: Any], marker: (Int) -> String) -> [String] {
            (dict["items"] as? [[String: Any]] ?? []).enumerated().compactMap { index, item in
                let text = blocks(item["content"] as? [Any] ?? []).joined(separator: " ")
                return text.isEmpty ? nil : marker(index) + text
            }
        }

        private func codeListing(_ dict: [String: Any]) -> [String] {
            let lines = (dict["code"] as? [String] ?? [])
            guard !lines.isEmpty else { return [] }
            let syntax = (dict["syntax"] as? String).map { $0.filter { $0.isLetter || $0.isNumber } } ?? ""
            var shown = Array(lines.prefix(DocCRenderConverter.maxCodeLines))
            if lines.count > shown.count { shown.append("…") }
            return ["```" + syntax] + shown + ["```"]
        }
    }
}
