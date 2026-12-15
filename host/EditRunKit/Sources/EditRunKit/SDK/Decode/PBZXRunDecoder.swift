import Foundation

/// Decodes the bytes of one Range request covering consecutive pbzx chunks: chunk data with a
/// 16-byte pbzx header (big-endian usize, csize) between each pair. Input may arrive in any
/// split. Output is emitted with its offset in the decompressed stream, and each chunk's end
/// is reported. Every inter-chunk header is checked against the index.
final class PBZXRunDecoder {
    enum Failure: Error, Equatable {
        /// The input ended inside this chunk (or its header).
        case shortChunk(Int)
        /// The chunk decoded to a length other than the index's `ulen`.
        case ulenMismatch(Int)
        /// The pbzx header before this chunk disagrees with the index.
        case headerMismatch(Int)
        case trailingData
        /// The xz stream of this chunk is corrupt or truncated.
        case xz(Int)
    }

    enum Event {
        case data(offset: Int, bytes: UnsafeRawBufferPointer)
        case chunkCompleted(Int)
    }

    private enum Phase {
        case data(consumed: Int, produced: Int, xz: XZDecoder?)
        case header([UInt8])
        case done
    }

    private let chunks: [SDKIndex.Chunk]
    private var current = 0
    private var phase: Phase

    init(chunks: [SDKIndex.Chunk]) {
        self.chunks = chunks
        phase = chunks.isEmpty ? .done : .data(consumed: 0, produced: 0, xz: nil)
    }

    func feed(_ bytes: UnsafeRawBufferPointer, emit: (Event) throws -> Void) throws {
        var rest = bytes[...]
        while !rest.isEmpty {
            switch phase {
            case .done:
                throw Failure.trailingData
            case .header(var buffer):
                let take = min(SDKIndex.pbzxChunkHeaderLength - buffer.count, rest.count)
                buffer.append(contentsOf: rest.prefix(take))
                rest = rest.dropFirst(take)
                phase = .header(buffer)
                if buffer.count == SDKIndex.pbzxChunkHeaderLength { try startNextChunk(header: buffer) }
            case .data(let consumed, let produced, let xz):
                let chunk = chunks[current]
                let take = min(chunk.clen - consumed, rest.count)
                let piece = UnsafeRawBufferPointer(rebasing: rest.prefix(take))
                rest = rest.dropFirst(take)
                let decoder = try xz ?? (chunk.raw ? nil : XZDecoder())
                var out = produced
                try decode(piece, chunk: chunk, xz: decoder, produced: &out, emit: emit)
                phase = .data(consumed: consumed + take, produced: out, xz: decoder)
                if consumed + take == chunk.clen { try completeChunk(produced: out, xz: decoder, emit: emit) }
            }
        }
    }

    /// Throws unless every chunk arrived complete.
    func finish() throws {
        guard case .done = phase else { throw Failure.shortChunk(chunks[current].i) }
    }

    private func decode(_ piece: UnsafeRawBufferPointer, chunk: SDKIndex.Chunk, xz: XZDecoder?,
                        produced: inout Int, emit: (Event) throws -> Void) throws {
        guard !piece.isEmpty else { return }
        if let xz {
            var total = produced
            do {
                try xz.feed(piece) { out in
                    try self.emitData(out, chunk: chunk, at: total, emit: emit)
                    total += out.count
                }
            } catch let failure as Failure { throw failure } catch { throw Failure.xz(chunk.i) }
            produced = total
        } else {
            try emitData(piece, chunk: chunk, at: produced, emit: emit)
            produced += piece.count
        }
    }

    private func emitData(_ bytes: UnsafeRawBufferPointer, chunk: SDKIndex.Chunk, at produced: Int,
                          emit: (Event) throws -> Void) throws {
        guard produced + bytes.count <= chunk.ulen else { throw Failure.ulenMismatch(chunk.i) }
        try emit(.data(offset: chunk.uoff + produced, bytes: bytes))
    }

    private func completeChunk(produced: Int, xz: XZDecoder?, emit: (Event) throws -> Void) throws {
        let chunk = chunks[current]
        var total = produced
        if let xz {
            do {
                try xz.finish { out in
                    try self.emitData(out, chunk: chunk, at: total, emit: emit)
                    total += out.count
                }
            } catch let failure as Failure { throw failure } catch { throw Failure.xz(chunk.i) }
        }
        guard total == chunk.ulen else { throw Failure.ulenMismatch(chunk.i) }
        try emit(.chunkCompleted(chunk.i))
        phase = current + 1 < chunks.count ? .header([]) : .done
    }

    private func startNextChunk(header: [UInt8]) throws {
        let next = chunks[current + 1]
        let usize = header[0..<8].reduce(0) { $0 << 8 | Int($1) }
        let csize = header[8..<16].reduce(0) { $0 << 8 | Int($1) }
        guard usize == next.ulen, csize == next.clen else { throw Failure.headerMismatch(next.i) }
        current += 1
        phase = .data(consumed: 0, produced: 0, xz: nil)
    }
}
