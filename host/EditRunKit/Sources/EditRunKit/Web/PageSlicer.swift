import Foundation

/// Which part of a page a read_page call wants. One at a time.
public enum PageSlice: Equatable, Sendable, Codable {
    case outline
    case section(Int)
    case query(String)
    case links
}

extension PageSlice {
    /// How the feed and `agent.json` name the slice: outline, section 3, “query” or links.
    public var label: String {
        switch self {
        case .outline: "outline"
        case .section(let n): "section \(n)"
        case .query(let query): "“\(query)”"
        case .links: "links"
        }
    }
}

public enum SliceResult: Equatable, Sendable {
    case text(String)
    case error(String)
}

/// Cuts a `PageDocument` down to the smallest useful slice. Page text in any slice stays within `chunkBytes`; the
/// title line, the outline and the link table sit on top of that.
public enum PageSlicer {
    public static let chunkBytes = 8 * 1024
    /// Room for the title line and a 60-entry outline above the page text.
    public static let maxOverheadBytes = 5 * 1024
    public static let maxOutlineEntries = 60
    public static let maxLinks = 60
    static let queryChunkWords = 300
    /// The title, a link's text and a URL each stay within these, wherever they come from.
    static let maxTitleBytes = 200
    static let maxLinkTextBytes = 300
    static let maxURLBytes = 300
    private static let maxHeadingLabel = 60

    public struct OutlineEntry: Equatable, Sendable {
        public let index: Int
        public let heading: String
        public let level: Int
        public let bytes: Int
    }

    public static func outline(_ page: PageDocument) -> [OutlineEntry] {
        page.sections.enumerated().map { offset, section in
            OutlineEntry(index: offset + 1, heading: section.heading ?? "(intro)", level: max(section.level, 1),
                         bytes: section.markdown.utf8.count)
        }
    }

    public static func slice(_ page: PageDocument, _ slice: PageSlice) -> SliceResult {
        switch slice {
        case .outline: .text(overview(page))
        case .section(let n): section(page, n)
        case .query(let query): search(page, query)
        case .links: links(page)
        }
    }

    // MARK: Slices

    /// The title as the model, the feed and the history stubs see it: at most `maxTitleBytes`.
    public static func displayTitle(_ page: PageDocument) -> String { capped(page.title, bytes: maxTitleBytes) }

    private static func titleLine(_ page: PageDocument) -> String {
        "# \(displayTitle(page)) — \(capped(page.finalURL, bytes: maxURLBytes))"
    }

    private static func overview(_ page: PageDocument) -> String {
        let entries = outline(page)
        var lines = [titleLine(page), "", "Outline (\(entries.count) section\(entries.count == 1 ? "" : "s")):"]
        let baseLevel = entries.map(\.level).min() ?? 1
        for entry in entries.prefix(maxOutlineEntries) {
            let indent = String(repeating: "  ", count: min(max(entry.level - baseLevel, 0), 3))
            lines.append("\(indent)\(entry.index). \(label(entry.heading)) — \(AssetSize.label(entry.bytes))")
        }
        if entries.count > maxOutlineEntries { lines.append("+\(entries.count - maxOutlineEntries) more headings") }

        var body = ""
        var included = 0
        for section in page.sections {
            let next = body.isEmpty ? section.markdown : body + "\n\n" + section.markdown
            if next.utf8.count > chunkBytes {
                if body.isEmpty { body = cut(section.markdown, to: chunkBytes); included = 1 }
                break
            }
            body = next
            included += 1
        }
        lines += ["", body]
        let remaining = page.sections.count - included
        if remaining > 0 { lines += ["", "\(remaining) more section\(remaining == 1 ? "" : "s"); pass section to read one."] }
        return lines.joined(separator: "\n")
    }

    private static func section(_ page: PageDocument, _ n: Int) -> SliceResult {
        guard n >= 1, n <= page.sections.count else {
            return .error("This page has no section \(n); valid sections are 1 to \(page.sections.count).")
        }
        let section = page.sections[n - 1]
        var out = "\(titleLine(page))\nSection \(n) of \(page.sections.count)\n\n"
        if section.markdown.utf8.count > chunkBytes {
            out += cut(section.markdown, to: chunkBytes) + "\n\n[cut: this section continues; pass query to find specific text in it.]"
        } else {
            out += section.markdown
        }
        return .text(out)
    }

    struct Chunk {
        let section: Int
        let heading: String
        let text: String
    }

    private static func search(_ page: PageDocument, _ query: String) -> SliceResult {
        let chunks = chunks(of: page)
        let ranked = BM25.rank(query: query, chunks: chunks.map { $0.heading + "\n" + $0.text })
        guard !ranked.isEmpty else {
            return .error("Nothing on this page matches “\(query)”. Try other words, or read the outline (call read_page without query).")
        }
        var picked: [Int] = []
        var used = 0
        for hit in ranked {
            let size = chunks[hit.index].text.utf8.count
            if !picked.isEmpty, used + size > chunkBytes { continue }
            picked.append(hit.index)
            used += size
        }
        var out = "\(titleLine(page))\nBest matches for “\(query)” (pass section to read a whole section):"
        for index in picked.sorted() {
            let chunk = chunks[index]
            let title = chunk.heading.isEmpty ? "" : ": \(label(chunk.heading))"
            out += "\n\n[section \(chunk.section)\(title)]\n" + cut(chunk.text, to: chunkBytes)
        }
        return .text(out)
    }

    /// At most `maxLinks` links, each cut to `maxLinkTextBytes` and `maxURLBytes`, and at most `chunkBytes` of them in all.
    private static func links(_ page: PageDocument) -> SliceResult {
        guard !page.links.isEmpty else { return .text("\(titleLine(page))\nThis page has no links.") }
        var lines = [titleLine(page), "Links (\(page.links.count)):"]
        var used = 0
        var shown = 0
        for (offset, link) in page.links.prefix(maxLinks).enumerated() {
            let line = "[\(offset + 1)] \(capped(link.text, bytes: maxLinkTextBytes)) — \(capped(link.url, bytes: maxURLBytes))"
            guard shown == 0 || used + line.utf8.count + 1 <= chunkBytes else { break }
            lines.append(line)
            used += line.utf8.count + 1
            shown += 1
        }
        if page.links.count > shown { lines.append("+\(page.links.count - shown) more") }
        return .text(lines.joined(separator: "\n"))
    }

    // MARK: Chunking

    /// Paragraph-aligned chunks of about `queryChunkWords` words and at most `chunkBytes`, never crossing a section. A
    /// paragraph or code block bigger than that is split first, so every part of the page is reachable by query.
    static func chunks(of page: PageDocument) -> [Chunk] {
        var result: [Chunk] = []
        for (offset, section) in page.sections.enumerated() {
            var current: [String] = []
            var words = 0
            var bytes = 0
            func close() {
                if !current.isEmpty { result.append(Chunk(section: offset + 1, heading: section.heading ?? "", text: current.joined(separator: "\n\n"))) }
                current = []; words = 0; bytes = 0
            }
            for paragraph in section.markdown.components(separatedBy: "\n\n") {
                let fits = wordCount(paragraph) <= queryChunkWords && paragraph.utf8.count <= chunkBytes
                for piece in fits ? [paragraph] : split(paragraph) {
                    let count = wordCount(piece), size = piece.utf8.count + 2
                    if words > 0, words + count > queryChunkWords || bytes + size > chunkBytes { close() }
                    current.append(piece)
                    words += count
                    bytes += size
                }
            }
            close()
        }
        return result
    }

    private static func wordCount(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    /// Pieces of at most `queryChunkWords` words and `chunkBytes`, each ending at a sentence, a line or a word boundary.
    private static func split(_ text: String) -> [String] {
        var pieces: [String] = []
        var start = text.startIndex
        while start < text.endIndex {
            let end = pieceEnd(in: text, from: start)
            let piece = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !piece.isEmpty { pieces.append(piece) }
            start = end
        }
        return pieces
    }

    /// Where the piece starting at `start` ends: after the last sentence, else line, else word that leaves at least half
    /// the piece, otherwise at the limit itself (a word start, or mid-word inside a word longer than the cap). It walks
    /// unicode scalars, so a grapheme cluster bigger than the cap (zalgo text) is cut at a scalar boundary instead of
    /// stalling, and a piece always holds at least one scalar.
    private static func pieceEnd(in text: String, from start: String.Index) -> String.Index {
        let scalars = text.unicodeScalars
        var index = start
        var words = 0, bytes = 0
        var inWord = false
        var previous: Unicode.Scalar = " "
        var sentence: (at: String.Index, used: Int)?, line: (at: String.Index, used: Int)?, word: (at: String.Index, used: Int)?
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let size = UTF8.width(scalar)
            if bytes + size > chunkBytes { break }
            if scalar.properties.isWhitespace {
                if inWord {
                    inWord = false
                    word = (index, bytes)
                    if sentenceEnders.contains(previous) { sentence = (index, bytes) }
                }
                if newlines.contains(scalar) { line = (index, bytes) }
            } else if !inWord {
                if words == queryChunkWords { break }
                inWord = true
                words += 1
            }
            previous = scalar
            bytes += size
            index = scalars.index(after: index)
        }
        guard index < scalars.endIndex else { return scalars.endIndex }
        for candidate in [sentence, line, word] {
            if let candidate, candidate.used >= bytes / 2, candidate.at > start { return candidate.at }
        }
        return index > start ? index : scalars.index(after: start)
    }

    private static let sentenceEnders: Set<Unicode.Scalar> = [".", "!", "?"]
    private static let newlines = CharacterSet.newlines

    // MARK: Text helpers

    /// `text` within `limit` UTF-8 bytes, ending in "…" when it was cut, always on a character boundary.
    static func capped(_ text: String, bytes limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var end = text.utf8.index(text.utf8.startIndex, offsetBy: max(limit - 3, 0))
        while String.Index(end, within: text) == nil { end = text.utf8.index(before: end) }
        return String(text[..<end]) + "…"
    }

    private static func label(_ heading: String) -> String {
        heading.count > maxHeadingLabel ? String(heading.prefix(maxHeadingLabel - 1)) + "…" : heading
    }

    /// Cuts at the last paragraph or line break inside `limit` bytes, or at a character boundary when there is none.
    static func cut(_ text: String, to limit: Int) -> String {
        guard text.utf8.count > limit else { return text }
        var end = text.utf8.index(text.utf8.startIndex, offsetBy: limit)
        while String.Index(end, within: text) == nil { end = text.utf8.index(before: end) }
        let head = String(text[..<end])
        for separator in ["\n\n", "\n"] {
            if let range = head.range(of: separator, options: .backwards), head.distance(from: head.startIndex, to: range.lowerBound) > head.count / 2 {
                return String(head[..<range.lowerBound])
            }
        }
        return head
    }
}
