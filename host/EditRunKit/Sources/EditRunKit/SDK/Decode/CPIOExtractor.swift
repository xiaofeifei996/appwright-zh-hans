import Foundation

/// Receives the files the extractor pulls out of the archive.
protocol EntrySink: AnyObject {
    func open(_ entry: SDKIndex.Entry) throws -> EntryOutput
}

/// One file being written. `close` after the last byte; `discard` if extraction stops early.
protocol EntryOutput: AnyObject {
    func write(_ bytes: UnsafeRawBufferPointer) throws
    func close() throws
    func discard()
}

/// Pulls indexed files out of a decompressed odc cpio stream fed in contiguous pieces.
/// It jumps to each file's `hdr`, checks the header's name, size and type against the index,
/// and streams the data to the sink. Entries that aren't in the index are never parsed.
/// Entries sharing a `hdr` (hardlinks) all receive the data.
final class CPIOExtractor {
    enum Failure: Error, Equatable {
        /// The header at an entry's `hdr` doesn't match the index.
        case indexMismatch(String)
        /// The stream ended before this entry was complete.
        case truncated(String)
        case discontinuous
        /// The stream started after this entry's header.
        case missedHeader(String)
    }

    private enum State {
        case seeking
        case header([UInt8])
        case data(remaining: Int, outputs: [EntryOutput])
        case done
    }

    private let groups: [[SDKIndex.Entry]]
    private let names: [[UInt8]]
    private let sink: EntrySink
    private var group = 0
    private var position: Int?
    private var state: State

    init(index: SDKIndex, files: [SDKIndex.Entry], sink: EntrySink) {
        let sorted = files.sorted { ($0.hdr ?? 0, $0.path) < ($1.hdr ?? 0, $1.path) }
        var groups: [[SDKIndex.Entry]] = []
        for entry in sorted {
            if let last = groups.last?.first, last.hdr == entry.hdr { groups[groups.count - 1].append(entry) } else { groups.append([entry]) }
        }
        self.groups = groups
        names = groups.map { Array(index.archiveName(of: $0[0]).utf8) + [0] }
        self.sink = sink
        state = groups.isEmpty ? .done : .seeking
    }

    func consume(offset: Int, bytes: UnsafeRawBufferPointer) throws {
        if position == nil { position = offset }
        guard offset == position else { throw Failure.discontinuous }
        var rest = bytes[...]
        while !rest.isEmpty {
            let consumed = try step(rest)
            rest = rest.dropFirst(consumed)
            position! += consumed
        }
    }

    /// Stops early: discards the files still open.
    func abort() {
        if case .data(_, let outputs) = state { outputs.forEach { $0.discard() } }
        state = .done
    }

    func finish() throws {
        switch state {
        case .done: return
        case .data(_, let outputs): outputs.forEach { $0.discard() }
        case .seeking, .header: break
        }
        throw Failure.truncated(groups[group][0].path)
    }

    /// Advances the state machine over a prefix of `bytes`; returns how many bytes it used.
    private func step(_ bytes: Slice<UnsafeRawBufferPointer>) throws -> Int {
        switch state {
        case .done:
            return bytes.count
        case .seeking:
            let hdr = groups[group][0].hdr ?? 0
            guard position! <= hdr else { throw Failure.missedHeader(groups[group][0].path) }
            let skip = min(hdr - position!, bytes.count)
            if position! + skip == hdr { state = .header([]) }
            return skip
        case .header(var buffer):
            let needed = (buffer.count < ODCHeader.length ? ODCHeader.length : ODCHeader.length + names[group].count) - buffer.count
            let take = min(needed, bytes.count)
            buffer.append(contentsOf: bytes.prefix(take))
            state = .header(buffer)
            try checkHeader(buffer)
            return take
        case .data(let remaining, let outputs):
            let take = min(remaining, bytes.count)
            let piece = UnsafeRawBufferPointer(rebasing: bytes.prefix(take))
            try guarded(outputs) { for output in outputs { try output.write(piece) } }
            state = .data(remaining: remaining - take, outputs: outputs)
            if remaining == take { try closeGroup(outputs) }
            return take
        }
    }

    private func checkHeader(_ buffer: [UInt8]) throws {
        let entry = groups[group][0]
        guard buffer.count >= ODCHeader.length else { return }
        guard let header = ODCHeader.parse(buffer), header.isRegularFile,
              header.nameSize == names[group].count, header.fileSize == entry.size else {
            throw Failure.indexMismatch(entry.path)
        }
        guard buffer.count == ODCHeader.length + header.nameSize else { return }
        guard buffer.dropFirst(ODCHeader.length).elementsEqual(names[group]) else { throw Failure.indexMismatch(entry.path) }
        let outputs = try openAll(groups[group])
        state = .data(remaining: header.fileSize, outputs: outputs)
        if header.fileSize == 0 { try closeGroup(outputs) }
    }

    private func openAll(_ entries: [SDKIndex.Entry]) throws -> [EntryOutput] {
        var outputs: [EntryOutput] = []
        try guarded(outputs) { for entry in entries { outputs.append(try sink.open(entry)) } }
        return outputs
    }

    private func closeGroup(_ outputs: [EntryOutput]) throws {
        try guarded(outputs) { for output in outputs { try output.close() } }
        group += 1
        state = group < groups.count ? .seeking : .done
    }

    /// Runs `body`; if it throws, discards every output of the current group first.
    private func guarded(_ outputs: [EntryOutput], _ body: () throws -> Void) throws {
        do { try body() } catch { outputs.forEach { $0.discard() }; throw error }
    }
}
