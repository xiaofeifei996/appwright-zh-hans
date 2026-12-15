import Foundation

extension SDKIndex {
    /// Bytes between consecutive chunks' data in the .xip: the next chunk's pbzx header.
    static let pbzxChunkHeaderLength = 16

    /// Enforces the format's invariants; the builder enforces the same ones.
    public func validate() throws {
        try validateChunks()
        let byID = Dictionary(chunks.map { ($0.i, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<String>()
        for entry in entries {
            try Self.checkPath(entry.path)
            guard seen.insert(entry.path).inserted else { throw SDKIndexError.duplicatePath(entry.path) }
            switch entry.kind {
            case .file: try validateFile(entry, byID: byID)
            case .dir: break
            case .symlink: try Self.checkSymlink(entry)
            }
        }
    }

    private func validateChunks() throws {
        let heap = xip.contentOffset..<(xip.contentOffset + xip.contentLength)
        for c in chunks {
            guard c.clen > 0, c.ulen > 0, c.raw == (c.clen == c.ulen), c.uoff >= 0,
                  heap.contains(c.off), c.off + c.clen <= heap.upperBound else { throw SDKIndexError.malformed }
        }
        for (a, b) in zip(chunks, chunks.dropFirst()) {
            guard a.i < b.i else { throw SDKIndexError.malformed }
            if b.i == a.i + 1, b.off != a.off + a.clen + Self.pbzxChunkHeaderLength || b.uoff != a.uoff + a.ulen {
                throw SDKIndexError.chunksNotContiguous(b.i)
            }
        }
    }

    private func validateFile(_ entry: Entry, byID: [Int: Chunk]) throws {
        guard let chunkID = entry.chunk, let hdr = entry.hdr, let size = entry.size, size >= 0,
              let sha = entry.sha256, Self.isSHA256Hex(sha), let end = dataEnd(of: entry) else {
            throw SDKIndexError.incompleteEntry(entry.path)
        }
        guard var chunk = byID[chunkID] else { throw SDKIndexError.chunkNotListed(path: entry.path, chunk: chunkID) }
        guard chunk.uoff <= hdr, hdr < chunk.uoff + chunk.ulen else { throw SDKIndexError.incompleteEntry(entry.path) }
        while chunk.uoff + chunk.ulen < end {
            guard let next = byID[chunk.i + 1] else { throw SDKIndexError.chunkNotListed(path: entry.path, chunk: chunk.i + 1) }
            chunk = next
        }
    }

    static func checkPath(_ path: String) throws {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              Array(path.utf8) == Array(path.precomposedStringWithCanonicalMapping.utf8) else {
            throw SDKIndexError.invalidPath(path)
        }
    }

    /// The target, resolved lexically from the link's directory, must stay inside the root.
    static func checkSymlink(_ entry: Entry) throws {
        guard let target = entry.target, !target.isEmpty, !target.hasPrefix("/"), !target.contains("\0") else {
            throw SDKIndexError.symlinkEscapes(entry.path)
        }
        var depth = entry.path.split(separator: "/").count - 1
        for component in target.split(separator: "/") where component != "." {
            depth += component == ".." ? -1 : 1
            guard depth >= 0 else { throw SDKIndexError.symlinkEscapes(entry.path) }
        }
    }

    static func isSHA256Hex(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}
