import Compression
import Foundation

/// Reads a zip's central directory and streams entries out of it: stored and deflate only,
/// no ZIP64, no encryption, one disk. Every offset and size is bounds-checked, and an entry's
/// output is checked against its declared size and CRC-32 as it streams, so a lying header
/// stops mid-entry instead of filling the disk.
final class ZipReader {
    enum Failure: Error, Equatable {
        case notAZip
        case unsupported(String)
        /// An entry is encrypted; names it.
        case encrypted(String)
        case corrupt(String)
        /// More entries or a bigger directory than the limits allow.
        case tooLarge
    }

    /// Bounds on the central directory, checked before any of it is read.
    struct Limits: Equatable {
        let maxEntries: Int
        let maxDirectoryBytes: Int
        static let none = Limits(maxEntries: .max, maxDirectoryBytes: .max)

        /// Room for every index entry twice over (a zip may add directories or a few stray files) and
        /// a fixed-size record with a path up to `maxPath` bytes and some extra fields for each.
        init(index: SDKIndex) {
            maxEntries = 2 * index.entries.count + Self.strayEntries
            maxDirectoryBytes = maxEntries * (Self.recordBytes + Self.maxPath + Self.maxExtras)
        }

        init(maxEntries: Int, maxDirectoryBytes: Int) { self.maxEntries = maxEntries; self.maxDirectoryBytes = maxDirectoryBytes }

        private static let strayEntries = 64
        private static let recordBytes = 46
        private static let maxPath = 1024
        private static let maxExtras = 128
    }

    struct Entry: Equatable {
        let name: String
        let method: UInt16
        let crc32: UInt32
        let compressedSize: Int
        let size: Int
        let localHeaderOffset: Int
        /// Unix mode from the external attributes (0 when the zip wasn't made on Unix).
        let mode: UInt32

        var isDirectory: Bool { name.hasSuffix("/") }
        var isSymlink: Bool { mode & 0o170000 == 0o120000 }
    }

    private static let pieceSize = 256 << 10
    private static let eocdLength = 22
    private static let maxComment = 0xFFFF

    let entries: [Entry]
    private let handle: FileHandle
    private let directoryOffset: Int

    init(url: URL, limits: Limits = .none) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw Failure.notAZip }
        self.handle = handle
        let length = Int((try? handle.seekToEnd()) ?? 0)
        let tail = try Self.read(handle, at: max(0, length - Self.eocdLength - Self.maxComment), count: min(length, Self.eocdLength + Self.maxComment))
        guard let eocd = Self.lastEOCD(in: tail) else { throw Failure.notAZip }
        let disk = tail.u16(eocd + 4), directoryDisk = tail.u16(eocd + 6)
        let count = Int(tail.u16(eocd + 10)), directorySize = Int(tail.u32(eocd + 12)), offset = Int(tail.u32(eocd + 16))
        guard disk == 0, directoryDisk == 0 else { throw Failure.unsupported("multi-disk zip") }
        guard count != 0xFFFF, offset != 0xFFFF_FFFF, directorySize != 0xFFFF_FFFF else { throw Failure.unsupported("ZIP64") }
        guard count <= limits.maxEntries, directorySize <= limits.maxDirectoryBytes else { throw Failure.tooLarge }
        let eocdOffset = length - tail.count + eocd
        guard offset + directorySize <= eocdOffset else { throw Failure.notAZip }
        directoryOffset = offset
        entries = try Self.parseDirectory(try Self.read(handle, at: offset, count: directorySize), count: count, limit: offset)
    }

    deinit { try? handle.close() }

    /// Streams `entry`'s bytes to `emit`, verifying its size and CRC-32.
    func read(_ entry: Entry, into emit: (UnsafeRawBufferPointer) throws -> Void) throws {
        let local = try Self.read(handle, at: entry.localHeaderOffset, count: 30)
        guard local.u32(0) == 0x0403_4B50 else { throw Failure.corrupt(entry.name) }
        let start = entry.localHeaderOffset + 30 + Int(local.u16(26)) + Int(local.u16(28))
        guard start + entry.compressedSize <= directoryOffset else { throw Failure.corrupt(entry.name) }
        var crc = GzipCRC32()
        var produced = 0
        func check(_ bytes: UnsafeRawBufferPointer) throws {
            produced += bytes.count
            guard produced <= entry.size else { throw Failure.corrupt(entry.name) }
            crc.update(bytes)
            try emit(bytes)
        }
        let inflater = entry.method == 8 ? try XZDecoder(algorithm: COMPRESSION_ZLIB) : nil
        var offset = start
        while offset < start + entry.compressedSize {
            let piece = try Self.read(handle, at: offset, count: min(Self.pieceSize, start + entry.compressedSize - offset))
            offset += piece.count
            try piece.withUnsafeBytes { bytes in
                if let inflater { try inflater.feed(bytes, emit: check) } else { try check(bytes) }
            }
        }
        do { try inflater?.finish(emit: check) } catch { throw Failure.corrupt(entry.name) }
        guard produced == entry.size, crc.value == entry.crc32 else { throw Failure.corrupt(entry.name) }
    }

    /// The whole entry in memory; for small entries.
    func data(of entry: Entry) throws -> Data {
        var data = Data(capacity: entry.size)
        try read(entry) { data.append(contentsOf: $0) }
        return data
    }

    private static func parseDirectory(_ directory: Data, count: Int, limit: Int) throws -> [Entry] {
        var entries: [Entry] = []
        var at = 0
        for _ in 0..<count {
            guard at + 46 <= directory.count, directory.u32(at) == 0x0201_4B50 else { throw Failure.notAZip }
            let flags = directory.u16(at + 8), method = directory.u16(at + 10)
            let nameLength = Int(directory.u16(at + 28)), extra = Int(directory.u16(at + 30)), comment = Int(directory.u16(at + 32))
            guard at + 46 + nameLength <= directory.count,
                  let name = String(data: directory.subdata(in: (at + 46)..<(at + 46 + nameLength)), encoding: .utf8) else {
                throw Failure.corrupt("entry name")
            }
            guard flags & 1 == 0 else { throw Failure.encrypted(name) }
            guard method == 0 || method == 8 else { throw Failure.unsupported("compression method \(method)") }
            let entry = Entry(name: name, method: method, crc32: directory.u32(at + 16), compressedSize: Int(directory.u32(at + 20)),
                              size: Int(directory.u32(at + 24)), localHeaderOffset: Int(directory.u32(at + 42)),
                              mode: directory.u32(at + 38) >> 16)
            guard entry.localHeaderOffset + 30 <= limit, method == 8 || entry.compressedSize == entry.size else { throw Failure.corrupt(name) }
            entries.append(entry)
            at += 46 + nameLength + extra + comment
        }
        return entries
    }

    private static func lastEOCD(in tail: Data) -> Int? {
        guard tail.count >= eocdLength else { return nil }
        return stride(from: tail.count - eocdLength, through: 0, by: -1).first { at in
            tail.u32(at) == 0x0605_4B50 && at + eocdLength + Int(tail.u16(at + 20)) == tail.count
        }
    }

    private static func read(_ handle: FileHandle, at offset: Int, count: Int) throws -> Data {
        do {
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.read(upToCount: count) ?? Data()
            guard data.count == count else { throw Failure.notAZip }
            return data
        } catch let failure as Failure { throw failure } catch { throw Failure.notAZip }
    }
}

private extension Data {
    func u16(_ at: Int) -> UInt16 { UInt16(self[startIndex + at]) | UInt16(self[startIndex + at + 1]) << 8 }
    func u32(_ at: Int) -> UInt32 { UInt32(u16(at)) | UInt32(u16(at + 2)) << 16 }
}
