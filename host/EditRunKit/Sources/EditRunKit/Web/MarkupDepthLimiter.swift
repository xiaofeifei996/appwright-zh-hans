import Foundation

/// Keeps hostile nesting away from the HTML parser. SwiftSoup doesn't recurse on deep input, but parsing an `<a>` around
/// thousands of nested elements takes time that grows with the square of the depth, and the page heuristics rescan
/// every subtree. Open tags past `maxDepth` are dropped, along with the closers that belong to them, so all the text
/// survives. Markup within the limit comes back unchanged.
///
/// It tracks a stack of open element names the way the HTML tokenizer and tree builder would: a closer pops down to its
/// own element and is ignored when nothing of that name is open. This is a model, not the parser: the extractor
/// still races parse and render against a wall-clock budget for anything the model gets wrong.
enum MarkupDepthLimiter {
    /// Elements that never push: void ones, and ones whose end tag is optional, so an unclosed `<li>` or `<p>` isn't
    /// nesting (the parser closes it when the next one opens). None can nest without a counted element around it.
    private static let uncounted: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
        "p", "li", "dt", "dd", "tr", "td", "th", "thead", "tbody", "tfoot", "option", "optgroup", "colgroup", "caption",
        "rt", "rp", "html", "head", "body",
    ]
    /// Elements whose content is text, not markup, up to their own matching close tag.
    private static let rawText: Set<String> = ["script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes"]

    private static let lessThan = UInt8(ascii: "<"), greaterThan = UInt8(ascii: ">"), slash = UInt8(ascii: "/")
    private static let bang = UInt8(ascii: "!"), question = UInt8(ascii: "?"), dash = UInt8(ascii: "-")
    private static let equals = UInt8(ascii: "="), doubleQuote = UInt8(ascii: "\""), singleQuote = UInt8(ascii: "'")
    private static let closeBracket = UInt8(ascii: "]")

    static func limit(_ html: String, maxDepth: Int) -> String {
        let bytes = Array(html.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var stack: [String] = []
        var open: [String: Int] = [:]
        var dropped: [String: Int] = [:]
        var index = 0
        var changed = false

        func copy(_ range: Range<Int>) { output.append(contentsOf: bytes[range]) }

        while index < bytes.count {
            guard bytes[index] == lessThan, index + 1 < bytes.count else { output.append(bytes[index]); index += 1; continue }
            let next = bytes[index + 1]
            if next == bang {
                let end = declarationEnd(in: bytes, from: index + 2)
                copy(index..<end); index = end
                continue
            }
            if next == question {
                let end = bogusCommentEnd(in: bytes, from: index + 2)
                copy(index..<end); index = end
                continue
            }
            if next == slash {
                guard index + 2 < bytes.count else { copy(index..<bytes.count); index = bytes.count; continue }
                if bytes[index + 2] == greaterThan {
                    copy(index..<index + 3); index += 3 // `</>` is ignored by the parser
                    continue
                }
                if !isLetter(bytes[index + 2]) {
                    let end = bogusCommentEnd(in: bytes, from: index + 2)
                    copy(index..<end); index = end
                    continue
                }
            } else if !isLetter(next) {
                output.append(bytes[index]); index += 1
                continue
            }

            let closing = next == slash
            let nameStart = index + (closing ? 2 : 1)
            let tag = scanTag(in: bytes, nameStart: nameStart)
            let name = String(decoding: bytes[nameStart..<tag.nameEnd], as: UTF8.self).lowercased()
            let token = index..<tag.end
            index = tag.end

            if uncounted.contains(name) {
                copy(token)
            } else if closing {
                if let count = dropped[name], count > 0 {
                    dropped[name] = count - 1
                    changed = true
                } else {
                    if open[name, default: 0] > 0 {
                        while let top = stack.popLast() {
                            open[top, default: 1] -= 1
                            if top == name { break }
                        }
                    }
                    copy(token)
                }
            } else if tag.selfClosing {
                copy(token)
            } else if stack.count >= maxDepth {
                dropped[name, default: 0] += 1
                changed = true
            } else {
                stack.append(name)
                open[name, default: 0] += 1
                copy(token)
                if rawText.contains(name) {
                    let end = rawTextEnd(of: name, in: bytes, from: index)
                    copy(index..<end); index = end
                }
            }
        }
        return changed ? String(decoding: output, as: UTF8.self) : html
    }

    // MARK: Scanning

    private static func isLetter(_ byte: UInt8) -> Bool { (65...90).contains(byte) || (97...122).contains(byte) }
    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D }

    /// A tag's name runs to whitespace, `/` or `>`; then the attribute states decide where the tag ends, so a quote
    /// opens a value only straight after `=`.
    private static func scanTag(in bytes: [UInt8], nameStart: Int) -> (nameEnd: Int, end: Int, selfClosing: Bool) {
        var index = nameStart
        while index < bytes.count, !isSpace(bytes[index]), bytes[index] != slash, bytes[index] != greaterThan { index += 1 }
        let nameEnd = index

        enum State { case beforeName, name, afterName, beforeValue, doubleQuoted, singleQuoted, unquoted, afterQuoted, selfClosing }
        var state = State.beforeName
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            switch state {
            case .beforeName:
                if isSpace(byte) { break }
                if byte == slash { state = .selfClosing } else if byte == greaterThan { return (nameEnd, index, false) } else { state = .name }
            case .name:
                if isSpace(byte) { state = .afterName } else if byte == slash { state = .selfClosing }
                else if byte == greaterThan { return (nameEnd, index, false) } else if byte == equals { state = .beforeValue }
            case .afterName:
                if isSpace(byte) { break }
                if byte == slash { state = .selfClosing } else if byte == equals { state = .beforeValue }
                else if byte == greaterThan { return (nameEnd, index, false) } else { state = .name }
            case .beforeValue:
                if isSpace(byte) { break }
                if byte == doubleQuote { state = .doubleQuoted } else if byte == singleQuote { state = .singleQuoted }
                else if byte == greaterThan { return (nameEnd, index, false) } else { state = .unquoted }
            case .doubleQuoted:
                if byte == doubleQuote { state = .afterQuoted }
            case .singleQuoted:
                if byte == singleQuote { state = .afterQuoted }
            case .unquoted:
                if isSpace(byte) { state = .beforeName } else if byte == greaterThan { return (nameEnd, index, false) }
            case .afterQuoted:
                if isSpace(byte) { state = .beforeName } else if byte == slash { state = .selfClosing }
                else if byte == greaterThan { return (nameEnd, index, false) } else { state = .beforeName; index -= 1 }
            case .selfClosing:
                if byte == greaterThan { return (nameEnd, index, true) }
                state = .beforeName; index -= 1
            }
        }
        return (nameEnd, bytes.count, false)
    }

    /// One past the end of what follows `<!`: a comment (with the spec's abrupt closes), a CDATA section (to `]]>`), or a
    /// doctype or bogus comment (to the next `>`).
    private static func declarationEnd(in bytes: [UInt8], from start: Int) -> Int {
        if matches("--", in: bytes, at: start) { return commentEnd(in: bytes, from: start + 2) }
        if matches("[CDATA[", in: bytes, at: start, ignoringCase: false) {
            var index = start + 7
            while index + 2 < bytes.count {
                if bytes[index] == closeBracket, bytes[index + 1] == closeBracket, bytes[index + 2] == greaterThan { return index + 3 }
                index += 1
            }
            return bytes.count
        }
        return bogusCommentEnd(in: bytes, from: start)
    }

    private static func bogusCommentEnd(in bytes: [UInt8], from start: Int) -> Int {
        var index = start
        while index < bytes.count {
            if bytes[index] == greaterThan { return index + 1 }
            index += 1
        }
        return bytes.count
    }

    /// The HTML comment states: `<!-->` and `<!--->` close an empty comment, `--!>` closes a comment, and a `<!--` inside
    /// a comment hands the next character to the end state.
    private static func commentEnd(in bytes: [UInt8], from start: Int) -> Int {
        enum State { case start, startDash, body, endDash, end, endBang }
        var state = State.start
        var index = start
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            switch state {
            case .start:
                if byte == dash { state = .startDash } else if byte == greaterThan { return index } else { state = .body }
            case .startDash:
                if byte == dash { state = .end } else if byte == greaterThan { return index } else { state = .body }
            case .body:
                if byte == dash {
                    state = .endDash
                } else if byte == lessThan, matches("!--", in: bytes, at: index) {
                    index += 3
                    state = .end
                }
            case .endDash:
                state = byte == dash ? .end : .body
            case .end:
                if byte == greaterThan { return index } else if byte == bang { state = .endBang } else if byte != dash { state = .body }
            case .endBang:
                if byte == greaterThan { return index } else if byte == dash { state = .endDash } else { state = .body }
            }
        }
        return bytes.count
    }

    /// The index of the `</name` that ends a raw-text element's content: the name (any case) then whitespace, `/` or `>`.
    private static func rawTextEnd(of name: String, in bytes: [UInt8], from start: Int) -> Int {
        let needle = Array(name.utf8)
        var index = start
        while index + 2 + needle.count < bytes.count {
            if bytes[index] == lessThan, bytes[index + 1] == slash,
               needle.indices.allSatisfy({ bytes[index + 2 + $0] | 0x20 == needle[$0] }) {
                let after = bytes[index + 2 + needle.count]
                if isSpace(after) || after == slash || after == greaterThan { return index }
            }
            index += 1
        }
        return bytes.count
    }

    private static func matches(_ text: String, in bytes: [UInt8], at index: Int, ignoringCase: Bool = false) -> Bool {
        let expected = Array(text.utf8)
        guard index + expected.count <= bytes.count else { return false }
        return expected.indices.allSatisfy { ignoringCase ? bytes[index + $0] | 0x20 == expected[$0] | 0x20 : bytes[index + $0] == expected[$0] }
    }
}
