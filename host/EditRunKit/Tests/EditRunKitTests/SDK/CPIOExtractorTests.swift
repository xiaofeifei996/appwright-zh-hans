import Foundation
import Testing
@testable import EditRunKit

/// Collects every entry's bytes in memory. Safe to share between concurrent extractors.
final class RecordingSink: EntrySink, @unchecked Sendable {
    final class Output: EntryOutput {
        let path: String
        var bytes = Data()
        var closed = false
        var discarded = false
        init(path: String) { self.path = path }
        func write(_ bytes: UnsafeRawBufferPointer) throws { bytes.isEmpty ? () : self.bytes.append(contentsOf: bytes) }
        func close() throws { closed = true }
        func discard() { discarded = true }
    }

    private let lock = NSLock()
    private var opened: [Output] = []
    var outputs: [Output] { lock.lock(); defer { lock.unlock() }; return opened }
    func open(_ entry: SDKIndex.Entry) throws -> EntryOutput {
        let o = Output(path: entry.path)
        lock.lock(); opened.append(o); lock.unlock()
        return o
    }
    func bytes(_ path: String) -> Data? { outputs.first { $0.path == path && $0.closed }?.bytes }
}

@Suite struct CPIOExtractorTests {
    private let index: SDKIndex
    private let cpio: Data

    init() throws {
        index = try SDKIndex.decode(SDKFixture.indexBytes())
        cpio = try SDKFixture.cpio()
    }

    /// The archive bytes of an entry, before any transform.
    private func archiveData(_ entry: SDKIndex.Entry) -> Data {
        let end = index.dataEnd(of: entry)!
        return cpio.subdata(in: (end - entry.size!)..<end)
    }

    private func extract(files: [SDKIndex.Entry], from start: Int = 0, sizes: [Int], sink: RecordingSink = RecordingSink()) throws -> RecordingSink {
        let extractor = CPIOExtractor(index: index, files: files, sink: sink)
        var offset = start
        for part in pieces(cpio.subdata(in: start..<cpio.count), sizes: sizes) {
            try part.withUnsafeBytes { try extractor.consume(offset: offset, bytes: $0) }
            offset += part.count
        }
        try extractor.finish()
        return sink
    }

    @Test func extractsEntrySpanningChunkBoundary() throws {
        let big = try #require(index.files.first { $0.path.hasSuffix("Big.h") })
        let chunkSizes = index.chunks.map(\.ulen)
        let sink = try extract(files: [big], sizes: [index.chunks[0].uoff] + chunkSizes)
        #expect(sink.bytes(big.path) == archiveData(big))
    }

    @Test func headerSplitAcrossFeeds() throws {
        let sink = try extract(files: index.files, sizes: Array(repeating: 1, count: 5000) + Array(repeating: 7, count: 500))
        for file in index.files { #expect(sink.bytes(file.path) == archiveData(file), "\(file.path)") }
    }

    @Test func entryThroughAnArchiveSymlinkReadsTheRealFile() throws {
        let viaLink = try #require(index.files.first { $0.path == "usr/lib/swiftlink/shims/a.h" })
        let sink = try extract(files: [viaLink], sizes: [4096])
        #expect(sink.bytes(viaLink.path)?.count == 200)
    }

    @Test func hardlinkedEntriesSharingAHeaderEachGetTheData() throws {
        let links = index.files.filter { $0.path.hasSuffix("data.bin") || $0.path.hasSuffix("zalias.bin") }
        #expect(links.count == 2 && links[0].hdr == links[1].hdr)
        let sink = try extract(files: links, sizes: [999])
        #expect(sink.bytes("usr/lib/data.bin") == archiveData(links[0]))
        #expect(sink.bytes("usr/lib/zalias.bin") == archiveData(links[0]))
    }

    @Test func startsAtARunBoundary() throws {
        let run = try #require(index.runs.last)
        let sink = try extract(files: run.files, from: run.streamStart, sizes: [333])
        #expect(sink.outputs.map(\.path) == run.files.map(\.path))
        #expect(sink.outputs.allSatisfy { $0.closed })
    }

    @Test func nameMismatchFails() throws {
        let entry = try #require(index.files.first { $0.path == "SDKSettings.json" })
        let renamed = SDKIndex.Entry(path: entry.path, kind: .file, mode: entry.mode, chunk: entry.chunk, hdr: entry.hdr,
                                     size: entry.size, sha256: entry.sha256, src: "\(index.sdkPrefix)/SDKSettings.plist")
        #expect(throws: CPIOExtractor.Failure.indexMismatch("SDKSettings.json")) { try extract(files: [renamed], sizes: [100]) }
    }

    @Test func sizeMismatchFails() throws {
        let entry = try #require(index.files.first { $0.path == "SDKSettings.json" })
        let resized = SDKIndex.Entry(path: entry.path, kind: .file, mode: entry.mode, chunk: entry.chunk, hdr: entry.hdr,
                                     size: entry.size! + 1, sha256: entry.sha256)
        #expect(throws: CPIOExtractor.Failure.indexMismatch("SDKSettings.json")) { try extract(files: [resized], sizes: [100]) }
    }

    @Test func endingMidEntryDiscardsItsOutput() throws {
        let big = try #require(index.files.first { $0.path.hasSuffix("Big.h") })
        let sink = RecordingSink()
        let extractor = CPIOExtractor(index: index, files: [big], sink: sink)
        try cpio.prefix(index.dataEnd(of: big)! - 100).withUnsafeBytes { try extractor.consume(offset: 0, bytes: $0) }
        #expect(throws: CPIOExtractor.Failure.truncated(big.path)) { try extractor.finish() }
        #expect(sink.outputs.first?.discarded == true)
    }

    @Test func aGapInTheStreamFails() throws {
        let extractor = CPIOExtractor(index: index, files: index.files, sink: RecordingSink())
        try cpio.prefix(10).withUnsafeBytes { try extractor.consume(offset: 0, bytes: $0) }
        #expect(throws: CPIOExtractor.Failure.discontinuous) {
            try cpio.prefix(10).withUnsafeBytes { try extractor.consume(offset: 11, bytes: $0) }
        }
    }
}
