import Foundation

public enum SourcePosition {
    /// Converts a compiler position (1-based line, 1-based column counted in UTF-8 bytes) to an
    /// `NSRange` in UTF-16 units: from the position to the end of that line. Out-of-range input
    /// clamps (line to the last line, column to the line end); a column inside a multi-byte
    /// character rounds down to its start.
    public static func utf16Range(text: String, line: Int, column: Int) -> NSRange {
        let utf8 = text.utf8
        var lineStart = utf8.startIndex
        var currentLine = 1
        let target = max(line, 1)
        var cursor = utf8.startIndex
        while currentLine < target, cursor < utf8.endIndex {
            let next = utf8.index(after: cursor)
            if utf8[cursor] == UInt8(ascii: "\n") {
                currentLine += 1
                lineStart = next
            }
            cursor = next
        }
        if currentLine < target { lineStart = utf8.endIndex }  // line past EOF: end of text, empty range

        var lineEnd = lineStart
        while lineEnd < utf8.endIndex, utf8[lineEnd] != UInt8(ascii: "\n") { lineEnd = utf8.index(after: lineEnd) }
        if lineEnd > lineStart, utf8[utf8.index(before: lineEnd)] == UInt8(ascii: "\r") { lineEnd = utf8.index(before: lineEnd) }

        var offset = min(max(column - 1, 0), utf8.distance(from: lineStart, to: lineEnd))
        var position = utf8.index(lineStart, offsetBy: offset)
        while offset > 0, position.samePosition(in: text.utf16) == nil {
            offset -= 1
            position = utf8.index(lineStart, offsetBy: offset)
        }
        let start = text.utf16.distance(from: text.utf16.startIndex, to: position.samePosition(in: text.utf16) ?? position)
        let end = text.utf16.distance(from: text.utf16.startIndex, to: lineEnd.samePosition(in: text.utf16) ?? lineEnd)
        return NSRange(location: start, length: max(end - start, 0))
    }
}
