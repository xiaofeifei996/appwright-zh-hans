import Foundation
import Testing
@testable import EditRunKit

@Suite struct XZDecoderTests {
    private func decode(_ parts: [Data]) throws -> Data {
        let decoder = try XZDecoder()
        var out = Data()
        for part in parts {
            try part.withUnsafeBytes { try decoder.feed($0) { out.append(contentsOf: $0) } }
        }
        try decoder.finish { out.append(contentsOf: $0) }
        return out
    }

    private func firstXZChunk() throws -> (Data, Data) {
        let chunk = try #require(try SDKFixture.rawChunks().first { !$0.raw })
        return (SDKFixture.compressed(chunk, in: try SDKFixture.xip()), SDKFixture.expected(chunk, in: try SDKFixture.cpio()))
    }

    @Test func decodesFixtureChunkInPieces() throws {
        let (input, expected) = try firstXZChunk()
        #expect(try decode(pieces(input, sizes: [1, 7])) == expected)
    }

    @Test func decodesEveryFixtureChunkWhole() throws {
        let xip = try SDKFixture.xip(), cpio = try SDKFixture.cpio()
        for chunk in try SDKFixture.rawChunks() where !chunk.raw {
            #expect(try decode([SDKFixture.compressed(chunk, in: xip)]) == SDKFixture.expected(chunk, in: cpio), "chunk \(chunk.i)")
        }
    }

    /// Regression: chunk 122 of the Xcode 27.2 .xip failed as corrupt whenever a network piece
    /// ended exactly where a 64 KB output buffer filled. Here the buffer is sized to the first
    /// piece's output, so that piece's input runs out the moment the buffer is full.
    @Test func decodesWhenAFeedEndsAsTheOutputBufferFills() throws {
        let (input, expected) = try firstXZChunk()
        let head = input.prefix(input.count / 2), tail = input.dropFirst(head.count)
        let probe = try XZDecoder(outputCapacity: expected.count + 1)
        var headOutput = 0
        try head.withUnsafeBytes { try probe.feed($0) { headOutput += $0.count } }
        try #require(headOutput > 0 && headOutput < expected.count)

        let decoder = try XZDecoder(outputCapacity: headOutput)
        var out = Data()
        for part in [head, tail] { try part.withUnsafeBytes { try decoder.feed($0) { out.append(contentsOf: $0) } } }
        try decoder.finish { out.append(contentsOf: $0) }
        #expect(out == expected)
    }

    @Test func rejectsCorruptStream() throws {
        var (input, _) = try firstXZChunk()
        input[input.count / 2] ^= 0xFF
        #expect(throws: XZDecoder.Failure.self) { try decode([input]) }
    }

    @Test func rejectsTruncatedStream() throws {
        let (input, _) = try firstXZChunk()
        #expect(throws: XZDecoder.Failure.truncated) { try decode([input.prefix(input.count - 9)]) }
    }

    @Test func rejectsTrailingBytes() throws {
        let (input, _) = try firstXZChunk()
        #expect(throws: XZDecoder.Failure.trailingData) { try decode([input + Data([0x42])]) }
    }
}
