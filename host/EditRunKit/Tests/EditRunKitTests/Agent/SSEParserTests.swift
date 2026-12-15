import Testing
import Foundation
@testable import EditRunKit

@Suite struct SSEParserTests {
    private func parse(_ chunks: [String]) -> [SSEEvent] {
        var parser = SSEParser()
        return chunks.flatMap { parser.feed(Data($0.utf8)) }
    }

    @Test func parsesEventAndData() {
        #expect(parse(["event: ping\ndata: {\"a\":1}\n\n"]) == [SSEEvent(event: "ping", data: #"{"a":1}"#)])
    }

    @Test func handlesCRLFLineEndings() {
        #expect(parse(["event: x\r\ndata: y\r\n\r\n"]) == [SSEEvent(event: "x", data: "y")])
    }

    @Test func handlesLoneCRLineEndings() {
        #expect(parse(["event: x\rdata: y\r\r"]) == [SSEEvent(event: "x", data: "y")])
    }

    @Test func ignoresCommentLinesAndUnknownFields() {
        #expect(parse([": keep-alive\nid: 7\nretry: 5\nevent: e\ndata: d\n\n"]) == [SSEEvent(event: "e", data: "d")])
    }

    @Test func joinsMultilineDataWithNewline() {
        #expect(parse(["data: a\ndata: b\ndata:c\n\n"]) == [SSEEvent(event: nil, data: "a\nb\nc")])
    }

    @Test func stripsOnlyOneLeadingSpace() {
        #expect(parse(["data:  two\n\n"]) == [SSEEvent(event: nil, data: " two")])
    }

    @Test func blankLineWithoutDataDispatchesNothing() {
        #expect(parse(["event: lonely\n\n\n\n"]).isEmpty)
    }

    @Test func eventNameDoesNotLeakIntoTheNextEvent() {
        let events = parse(["event: a\ndata: 1\n\ndata: 2\n\n"])
        #expect(events == [SSEEvent(event: "a", data: "1"), SSEEvent(event: nil, data: "2")])
    }

    @Test func chunksMaySplitMidLine() {
        #expect(parse(["event: pi", "ng\nda", "ta: x\n", "\n"]) == [SSEEvent(event: "ping", data: "x")])
    }

    @Test func chunksMaySplitInsideACRLF() {
        #expect(parse(["data: x\r", "\n\r", "\n"]) == [SSEEvent(event: nil, data: "x")])
    }

    @Test func chunksMaySplitInsideAMultiByteCharacter() {
        let bytes = Array("data: ✓é\n\n".utf8)
        var parser = SSEParser()
        let events = bytes.flatMap { parser.feed(Data([$0])) }
        #expect(events == [SSEEvent(event: nil, data: "✓é")])
    }

    @Test func incompleteTrailingEventIsNotDispatched() {
        #expect(parse(["data: unfinished\n"]).isEmpty)
    }
}
