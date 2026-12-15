import Testing
import Foundation
@testable import EditRunKit

@Suite struct SourcePositionTests {
    @Test func asciiPositionRunsToEndOfLine() {
        let text = "let a = 1\nlet b = 22\nlet c"
        let r = SourcePosition.utf16Range(text: text, line: 2, column: 5)
        #expect((text as NSString).substring(with: r) == "b = 22")
    }

    @Test func columnCountsUTF8BytesAcrossEmojiAndAccents() {
        let text = "let s = \"é😀\"; x"   // é = 2 bytes, 😀 = 4 bytes (2 UTF-16 units)
        let byteCol = Array("let s = \"é😀\"; ".utf8).count + 1
        let r = SourcePosition.utf16Range(text: text, line: 1, column: byteCol)
        #expect((text as NSString).substring(with: r) == "x")
    }

    @Test func columnInsideMultibyteCharacterRoundsDown() {
        let text = "aé b"
        let r = SourcePosition.utf16Range(text: text, line: 1, column: 3) // middle of é
        #expect((text as NSString).substring(with: r) == "é b")
    }

    @Test func outOfRangeColumnClampsToLineEnd() {
        let text = "ab\ncd"
        let r = SourcePosition.utf16Range(text: text, line: 1, column: 99)
        #expect(r == NSRange(location: 2, length: 0))
    }

    @Test func outOfRangeLineClampsToLastLineEnd() {
        let text = "ab\ncd"
        #expect(SourcePosition.utf16Range(text: text, line: 9, column: 1) == NSRange(location: 5, length: 0))
        #expect(SourcePosition.utf16Range(text: text, line: 0, column: 0) == NSRange(location: 0, length: 2))
        #expect(SourcePosition.utf16Range(text: "", line: 1, column: 1) == NSRange(location: 0, length: 0))
    }
}
