import Foundation

/// The files already written and verified; persisted so a restart skips them.
struct InstallJournal: Codable, Equatable, Sendable {
    let completed: Set<String>
    init(completed: Set<String> = []) { self.completed = completed }
    func adding(_ path: String) -> InstallJournal { InstallJournal(completed: completed.union([path])) }
}

/// One HTTP Range request: consecutive chunks (and the pbzx headers between them) plus the
/// files to extract from them.
struct RangeRequest: Equatable, Sendable {
    let chunks: [SDKIndex.Chunk]
    /// Files whose header sits in these chunks, in `hdr` order.
    let files: [SDKIndex.Entry]

    var byteRange: Range<Int> { chunks.first!.off..<(chunks.last!.off + chunks.last!.clen) }
    var byteCount: Int { byteRange.count }
}

/// Turns the index and the journal into Range requests: one per run of consecutive needed
/// chunks, skipping runs whose files are all done. A partly done run restarts at the chunk
/// holding the header of its first unfinished file and stops at the last chunk an unfinished
/// file needs, so resume works at chunk granularity.
enum FetchPlan {
    static func make(index: SDKIndex, journal: InstallJournal) -> [RangeRequest] {
        index.runs.compactMap { pending(chunks: $0.chunks, files: $0.files, index: index, journal: journal) }
    }

    /// What's left of one request after a failure: nil when the journal has all its files.
    static func resume(_ request: RangeRequest, index: SDKIndex, journal: InstallJournal) -> RangeRequest? {
        pending(chunks: request.chunks, files: request.files, index: index, journal: journal)
    }

    private static func pending(chunks: [SDKIndex.Chunk], files: [SDKIndex.Entry], index: SDKIndex,
                                journal: InstallJournal) -> RangeRequest? {
        let pending = files.filter { !journal.completed.contains($0.path) }
        guard let firstChunk = pending.compactMap(\.chunk).min(),
              let end = pending.compactMap({ index.dataEnd(of: $0) }).max() else { return nil }
        return RangeRequest(chunks: chunks.filter { $0.i >= firstChunk && $0.uoff < end }, files: pending)
    }
}
