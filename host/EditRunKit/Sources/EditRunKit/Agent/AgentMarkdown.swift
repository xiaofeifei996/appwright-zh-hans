import Foundation

/// The block structure of an agent reply's Markdown: headings, paragraphs, lists, quotes, fenced code and rules.
/// Inline styling (bold, italic, code, links) is left in the text for the view to render. Replies are short and
/// conversational, so this reads the common shapes rather than all of CommonMark; anything else is a paragraph.
public enum AgentMarkdown {
    /// Deepest list nesting shown (six levels): a reply can't push its text off the screen by indenting.
    public static let maxListIndent = 5

    public enum Block: Equatable, Sendable {
        case heading(level: Int, text: String)
        case paragraph(String)
        /// `indent` counts nesting levels of two spaces.
        case bullet(text: String, indent: Int)
        case numbered(number: Int, text: String, indent: Int)
        case quote(String)
        case code(String)
        case rule
    }

    public static func blocks(from markdown: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var code: [String]?

        func flushParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        func flushQuote() {
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))) }
            quote = []
        }

        for raw in markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if code != nil {
                if line.hasPrefix("```") { blocks.append(.code((code ?? []).joined(separator: "\n"))); code = nil } else { code?.append(raw) }
                continue
            }
            if line.hasPrefix("```") { flushParagraph(); flushQuote(); code = []; continue }
            if line.hasPrefix(">") {
                flushParagraph()
                quote.append(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                continue
            }
            flushQuote()
            if line.isEmpty { flushParagraph(); continue }
            if let block = structural(line, indent: min(raw.prefix { $0 == " " }.count / 2, maxListIndent)) {
                flushParagraph()
                blocks.append(block)
            } else {
                paragraph.append(line)
            }
        }
        flushParagraph(); flushQuote()
        // An unterminated fence still shows what was written.
        if let code { blocks.append(.code(code.joined(separator: "\n"))) }
        return blocks
    }

    private static func structural(_ line: String, indent: Int) -> Block? {
        if ["---", "***", "___"].contains(line) { return .rule }
        if line.hasPrefix("#") {
            let level = line.prefix { $0 == "#" }.count
            let rest = line.dropFirst(level)
            if (1...6).contains(level), rest.first == " " { return .heading(level: level, text: rest.trimmingCharacters(in: .whitespaces)) }
        }
        for marker in ["- ", "* ", "• "] where line.hasPrefix(marker) {
            return .bullet(text: String(line.dropFirst(marker.count)), indent: indent)
        }
        let digits = line.prefix { $0.isNumber }
        if !digits.isEmpty, let number = Int(digits), line.dropFirst(digits.count).hasPrefix(". ") {
            return .numbered(number: number, text: String(line.dropFirst(digits.count + 2)), indent: indent)
        }
        return nil
    }
}
