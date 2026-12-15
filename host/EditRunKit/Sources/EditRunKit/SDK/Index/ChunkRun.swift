import Foundation

/// A maximal group of consecutive needed chunks: one Range request, decoded front to back.
public struct ChunkRun: Equatable, Sendable {
    public let chunks: [SDKIndex.Chunk]
    /// File entries whose header sits in this run, in `hdr` order.
    public let files: [SDKIndex.Entry]

    /// The .xip bytes to fetch. The xar heap is contiguous, so this includes the 16-byte pbzx
    /// headers between the chunks.
    public var byteRange: Range<Int> { chunks.first!.off..<(chunks.last!.off + chunks.last!.clen) }
    public var streamStart: Int { chunks.first!.uoff }
}

extension SDKIndex {
    /// Maximal groups of consecutive chunk numbers, each with the files whose header it holds.
    public var runs: [ChunkRun] {
        var groups: [[Chunk]] = []
        for chunk in chunks {
            if let last = groups.last?.last, last.i + 1 == chunk.i { groups[groups.count - 1].append(chunk) } else { groups.append([chunk]) }
        }
        // One pass over the entries; files keep their index order within each run.
        var runOfChunk: [Int: Int] = [:]
        for (run, group) in groups.enumerated() { for chunk in group { runOfChunk[chunk.i] = run } }
        var files = Array(repeating: [Entry](), count: groups.count)
        for entry in entries where entry.kind == .file {
            if let run = entry.chunk.flatMap({ runOfChunk[$0] }) { files[run].append(entry) }
        }
        return zip(groups, files).map { ChunkRun(chunks: $0, files: $1) }
    }
}
