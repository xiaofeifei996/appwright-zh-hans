import Testing
import Foundation
@testable import EditRunKit

@Suite struct TextSliceTests {
    @Test func aWholeFileHasNoNote() {
        let data = Data("hello".utf8)
        #expect(TextSlice.text(from: data, totalBytes: 5, limit: 100) == "hello")
    }

    @Test func aCutFileGetsTheTruncatedNote() {
        let data = Data(String(repeating: "a", count: 2048).utf8)
        let text = TextSlice.text(from: data, totalBytes: 4096, limit: 2048)
        #expect(text?.hasSuffix("\n[Truncated: showing 2 KB of 4 KB]") == true)
    }

    @Test func aCutInsideAMultibyteCharacterDropsThePartialTail() {
        // "é" is two bytes, so a 3-byte cut of "aaé" ends in half a character.
        let full = Data("aaéb".utf8)
        let cut = full.prefix(3)
        let text = TextSlice.text(from: Data(cut), totalBytes: full.count, limit: 3)
        #expect(text?.hasPrefix("aa") == true)
        #expect(text?.contains("\u{FFFD}") == false)
        #expect(text?.contains("[Truncated") == true)
    }

    @Test func bytesThatAreNotUTF8GiveNil() {
        #expect(TextSlice.text(from: Data([0xFF, 0xFE, 0xFD, 0xFC]), totalBytes: 4, limit: 100) == nil)
    }
}
