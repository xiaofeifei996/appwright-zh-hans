import Foundation
import Testing
@testable import EditRunKit

@Suite struct PBZXRunDecoderTests {
    private struct Output { var bytes = Data(); var start: Int?; var completed: [Int] = []; var completedAt: [Int] = [] }

    private func mixedRun() throws -> ChunkRun {
        let runs = try SDKIndex.decode(SDKFixture.indexBytes()).runs
        return try #require(runs.first { run in run.chunks.contains { $0.raw } && run.chunks.contains { !$0.raw } && run.chunks.count >= 3 })
    }

    private func run(_ chunks: [SDKIndex.Chunk], input: Data, sizes: [Int] = [1, 7, 13, 100, 5]) throws -> Output {
        let decoder = PBZXRunDecoder(chunks: chunks)
        var out = Output()
        for part in pieces(input, sizes: sizes) {
            try part.withUnsafeBytes { buffer in
                try decoder.feed(buffer) { event in
                    switch event {
                    case .data(let offset, let bytes):
                        if out.start == nil { out.start = offset }
                        #expect(offset == out.start! + out.bytes.count, "output must be contiguous")
                        out.bytes.append(contentsOf: bytes)
                    case .chunkCompleted(let i):
                        out.completed.append(i); out.completedAt.append(out.start! + out.bytes.count)
                    }
                }
            }
        }
        try decoder.finish()
        return out
    }

    private func input(_ run: ChunkRun) throws -> Data { try SDKFixture.xip().subdata(in: run.byteRange) }

    @Test func decodesMixedRawAndXZRun() throws {
        let r = try mixedRun()
        let out = try run(r.chunks, input: input(r))
        let end = r.chunks.last!.uoff + r.chunks.last!.ulen
        #expect(out.start == r.streamStart)
        #expect(try out.bytes == SDKFixture.cpio().subdata(in: r.streamStart..<end))
    }

    @Test func reportsChunkBoundaries() throws {
        let r = try mixedRun()
        let out = try run(r.chunks, input: input(r))
        #expect(out.completed == r.chunks.map(\.i))
        #expect(out.completedAt == r.chunks.map { $0.uoff + $0.ulen })
    }

    @Test func startsMidRunForResume() throws {
        let r = try mixedRun()
        let tail = Array(r.chunks.dropFirst())
        let out = try run(tail, input: try SDKFixture.xip().subdata(in: tail.first!.off..<r.byteRange.upperBound))
        #expect(out.start == tail.first!.uoff)
        #expect(out.completed == tail.map(\.i))
    }

    @Test func failsOnShortChunk() throws {
        let r = try mixedRun()
        #expect(throws: PBZXRunDecoder.Failure.shortChunk(r.chunks.last!.i)) {
            try run(r.chunks, input: try input(r).dropLast(5))
        }
    }

    @Test func failsWhenAChunkDecodesToTheWrongLength() throws {
        // Start the run at an xz chunk, so no pbzx header precedes the lie and only the decode can catch it.
        let r = try mixedRun()
        let tail = Array(r.chunks.drop { $0.raw })
        let xz = tail[0]
        let lying = [SDKIndex.Chunk(i: xz.i, off: xz.off, clen: xz.clen, ulen: xz.ulen - 1, uoff: xz.uoff, raw: false)] + tail.dropFirst()
        let data = try SDKFixture.xip().subdata(in: xz.off..<r.byteRange.upperBound)
        #expect(throws: PBZXRunDecoder.Failure.ulenMismatch(xz.i)) { try run(lying, input: data) }
    }

    @Test func failsWhenThePBZXHeaderBetweenChunksDisagreesWithTheIndex() throws {
        let r = try mixedRun()
        var data = try input(r)
        let second = r.chunks[1]
        data[second.off - r.byteRange.lowerBound - 1] ^= 0x01  // low byte of the header's csize
        #expect(throws: PBZXRunDecoder.Failure.headerMismatch(second.i)) { try run(r.chunks, input: data) }
    }

    @Test func rejectsBytesPastTheRun() throws {
        let r = try mixedRun()
        #expect(throws: PBZXRunDecoder.Failure.trailingData) { try run(r.chunks, input: try input(r) + Data([0])) }
    }
}
