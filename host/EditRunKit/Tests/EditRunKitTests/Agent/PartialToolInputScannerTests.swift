import Testing
import Foundation
@testable import EditRunKit

/// A tool input whose name and contents exercise every escape the scanner decodes: an escaped quote and backslash,
/// `\n`, a tab, CRLF line ends, a non-ASCII character and an emoji sent as a surrogate pair.
private let tricky = #"""
{ "name" : "Fo\"o\\Bar.swift", "contents":"line one\nline \"two\"\r\n\tindented\\ é 😀 end\nlast\nfifth\nsixth no newline" }
"""#

// Prefixes are compared by scalar: String.hasPrefix works on Characters, and a CR alone isn't a prefix of the CRLF character.
private func decoded(_ json: String) throws -> (name: String, contents: String) {
    let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String])
    return (try #require(object["name"]), try #require(object["contents"]))
}

/// The lines a viewer should see for `contents` so far: CRLF is one line end, the open line counts if it has text.
private func expectedLines(_ contents: String) -> [String] {
    var lines = contents.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if lines.last == "" { lines.removeLast() }
    return lines
}

@Suite struct PartialToolInputScannerTests {
    @Test func theWholeInputDecodesToTheSameNameAndContentsAsJSON() throws {
        var scanner = PartialToolInputScanner()
        scanner.feed(tricky)
        let truth = try decoded(tricky)
        #expect(scanner.name == truth.name)
        #expect(scanner.contents.replacingOccurrences(of: "\r\n", with: "\n")
                == truth.contents.replacingOccurrences(of: "\r\n", with: "\n"))
        #expect(scanner.isContentsComplete)
    }

    @Test func splittingTheInputAtAnyOffsetGivesTheSameResultAsFeedingItWhole() throws {
        var whole = PartialToolInputScanner()
        whole.feed(tricky)
        let scalars = Array(tricky.unicodeScalars)
        for cut in 0...scalars.count {
            var scanner = PartialToolInputScanner()
            var first = String.UnicodeScalarView(); first.append(contentsOf: scalars[..<cut])
            var second = String.UnicodeScalarView(); second.append(contentsOf: scalars[cut...])
            scanner.feed(String(first))
            // Whatever the first half yielded is a prefix of the final answer: text never rewrites itself.
            #expect(whole.contents.unicodeScalars.starts(with: scanner.contents.unicodeScalars), "cut \(cut)")
            #expect(scanner.name == nil || scanner.name == whole.name, "cut \(cut)")
            scanner.feed(String(second))
            #expect(scanner.name == whole.name, "cut \(cut)")
            #expect(scanner.contents == whole.contents, "cut \(cut)")
            #expect(scanner.tailLines == whole.tailLines, "cut \(cut)")
            #expect(scanner.lineCount == whole.lineCount, "cut \(cut)")
        }
    }

    @Test func feedingOneScalarAtATimeNeverShowsHalfAnEscape() {
        var scanner = PartialToolInputScanner()
        var previous = ""
        for scalar in tricky.unicodeScalars {
            scanner.feed(String(scalar))
            #expect(scanner.contents.unicodeScalars.starts(with: previous.unicodeScalars))
            #expect(!scanner.contents.contains("\\u"), "an escape must be complete before it shows")
            #expect(!scanner.contents.unicodeScalars.contains("\u{FFFD}"), "a lone surrogate must wait for its pair")
            previous = scanner.contents
        }
    }

    @Test func theTailIsTheNewestFourLinesAndTheCountIsEveryLine() throws {
        var scanner = PartialToolInputScanner()
        scanner.feed(tricky)
        let lines = expectedLines(try decoded(tricky).contents)
        #expect(scanner.lineCount == lines.count)
        #expect(scanner.tailLines == Array(lines.suffix(PartialToolInputScanner.tailLineLimit)))
        #expect(scanner.tailLines.count == 4)
    }

    @Test func contentsMayComeBeforeTheNameAndTheNameWaitsUntilItIsComplete() {
        var scanner = PartialToolInputScanner()
        scanner.feed(#"{"contents":"abc\ndef","na"#)
        #expect(scanner.name == nil)
        #expect(scanner.contents == "abc\ndef")
        scanner.feed(#"me":"Late.sw"#)
        #expect(scanner.name == nil, "a half-streamed name must not show")
        scanner.feed(#"ift"}"#)
        #expect(scanner.name == "Late.swift")
        #expect(scanner.isContentsComplete)
    }

    @Test func otherKeysAndNestedValuesAreSkipped() {
        var scanner = PartialToolInputScanner()
        scanner.feed(#"{"extra":{"contents":"no","a":[1,"}"]},"n":12,"contents":"yes","flag":true}"#)
        #expect(scanner.contents == "yes")
        #expect(scanner.name == nil)
    }

    @Test func malformedInputDegradesWithoutCrashing() {
        for garbage in ["", "}", "[1,2", #"{"contents":"#, #"{"contents":"\x"}"#, #"{"contents": 5}"#, "not json at all", #"{"name":"a""#] {
            var scanner = PartialToolInputScanner()
            scanner.feed(garbage)
            #expect(scanner.tailLines.count <= 4)
        }
    }

    @Test func aLongLineIsClippedForThePreview() {
        var scanner = PartialToolInputScanner()
        scanner.feed(#"{"contents":"\#(String(repeating: "x", count: 1_000))"#)
        #expect(scanner.tailLines.first.map(\.count) == PartialToolInputScanner.lineLengthLimit)
    }

    @Test func aStreamingEditFileCallShowsEditingAndItsFileName() {
        var scanner = PartialToolInputScanner()
        scanner.feed(#"{"name":"Foo.swift","edits":[{"old_text":"let a = 1\nlet b"#)
        let preview = ToolInputPreview(index: 0, tool: "edit_file", name: scanner.name, tailLines: scanner.tailLines,
                                       lineCount: scanner.lineCount, isFinal: false, contents: scanner.contents)
        #expect(ToolInputPreview.streamedTools.contains("edit_file"))
        #expect(preview.title == "Editing Foo.swift")
        #expect(preview.contents.isEmpty)
        // An edit's typed text isn't the file, so the card never counts it as the file's lines.
        #expect(!preview.countsLines)
        let write = ToolInputPreview(index: 0, tool: "write_file", name: nil, tailLines: [], lineCount: 0, isFinal: false)
        #expect(write.title == "Writing…")
        #expect(write.countsLines)
    }
}
