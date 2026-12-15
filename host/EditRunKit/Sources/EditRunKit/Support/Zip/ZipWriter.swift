import Foundation

/// Minimal streaming ZIP writer (method 0 "stored", no compression, no ZIP64) for packaging IPAs in-process: no `zip`
/// binary, explicit Unix permissions so an executable keeps its +x bit, and deterministic output (fixed DOS time).
/// File contents stream through a bounded buffer (`bufferSize`), so memory stays flat however large an entry is, and
/// every file source is re-checked when it is opened (no symlink, regular file, one link, within the size limits).
public enum ZipWriter {
    /// How much of a file is held at once while its CRC and payload stream through.
    public static let bufferSize = 1 << 20

    public struct Entry: Sendable {
        public enum Source: Sendable { case data(Data), file(URL), none }

        public let path: String
        public let source: Source
        public let mode: UInt16

        public static func directory(_ path: String) -> Entry {
            Entry(path: path.hasSuffix("/") ? path : path + "/", source: .none, mode: 0o040755)
        }
        public static func file(_ path: String, data: Data, executable: Bool) -> Entry {
            Entry(path: path, source: .data(data), mode: executable ? 0o100755 : 0o100644)
        }
        public static func file(_ path: String, url: URL, executable: Bool) -> Entry {
            Entry(path: path, source: .file(url), mode: executable ? 0o100755 : 0o100644)
        }
        public var isDirectory: Bool { path.hasSuffix("/") }

    }

    public enum ZipError: Error, Equatable {
        case tooLarge(String)
        /// An entry name that could escape the extraction folder: absolute, containing `..`, a backslash or NUL, or empty.
        case invalidName(String)
        /// A file source that isn't a plain single-link regular file (a symlink, FIFO, device or hard link).
        case unsupportedSource(String)
        /// A file whose bytes changed between the checksum pass and the copy pass.
        case changedWhileReading(String)
    }

    private static let versionNeeded: UInt16 = 20
    private static let versionMadeBy: UInt16 = (3 << 8) | 20   // 3 = Unix, so external attrs carry the mode
    private static let utf8Flag: UInt16 = 0x0800
    private static let dosTime: UInt16 = 0
    private static let dosDate: UInt16 = (0 << 9) | (1 << 5) | 1  // 1980-01-01
    private static let msdosDirectoryAttribute: UInt32 = 0x10

    /// Writes `entries` to `url`, replacing whatever is there. A failure leaves nothing at `url`. The archive is built in
    /// a partial file next to `url` named with a fresh id, so concurrent writes can't touch each other's partials, and
    /// only that file is removed on failure. Honours task cancellation between entries and chunks.
    public static func write(_ entries: [Entry], to url: URL, limits: ZipLimits = .export) throws {
        guard entries.count <= UInt16.max else { throw ZipError.tooLarge("archive") }
        for entry in entries where !isSafeName(entry.path) { throw ZipError.invalidName(entry.path) }
        let partial = url.deletingLastPathComponent()
            .appendingPathComponent("\(url.lastPathComponent).\(UUID().uuidString).partial")
        let fm = FileManager.default
        guard fm.createFile(atPath: partial.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: partial.path])
        }
        do {
            let handle = try FileHandle(forWritingTo: partial)
            defer { try? handle.close() }
            try stream(entries, to: handle, limits: limits)
            try handle.close()
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
            try fm.moveItem(at: partial, to: url)
        } catch {
            try? fm.removeItem(at: partial)
            throw error
        }
    }

    static func isSafeName(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"), !path.contains("\\") else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false)
            .dropLast(path.hasSuffix("/") ? 1 : 0)
            .contains { $0 == ".." || $0 == "." || $0.isEmpty }
    }

    /// A file source opened and checked: the descriptor (closed by the caller) and its size.
    private struct OpenFile { let descriptor: Int32; let size: Int }

    private static func openFile(_ url: URL, name: String, limits: ZipLimits) throws -> OpenFile {
        // O_NOFOLLOW refuses a symlink at the last component; O_NONBLOCK lets a FIFO open so fstat can refuse it.
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw ZipError.unsupportedSource(name) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else {
            close(fd)
            throw ZipError.unsupportedSource(name)
        }
        guard info.st_size <= off_t(limits.maxFileBytes) else { close(fd); throw ZipError.tooLarge(name) }
        return OpenFile(descriptor: fd, size: Int(info.st_size))
    }

    /// Reads a descriptor from its start to the end in `bufferSize` chunks, handing each to `body`. Returns the byte count.
    private static func forEachChunk(of file: OpenFile, _ body: (UnsafeRawBufferPointer) throws -> Void) throws -> Int {
        guard lseek(file.descriptor, 0, SEEK_SET) == 0 else { throw CocoaError(.fileReadUnknown) }
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        var total = 0
        while true {
            try Task.checkCancellation()
            let got = buffer.withUnsafeMutableBytes { Darwin.read(file.descriptor, $0.baseAddress, bufferSize) }
            if got < 0 { throw CocoaError(.fileReadUnknown) }
            if got == 0 { return total }
            total += got
            try buffer.withUnsafeBytes { try body(UnsafeRawBufferPointer(rebasing: $0[0..<got])) }
        }
    }

    private static func stream(_ entries: [Entry], to handle: FileHandle, limits: ZipLimits) throws {
        var offset: UInt64 = 0
        var payloadTotal = 0
        var central = Data()
        for entry in entries {
            try Task.checkCancellation()
            let name = Data(entry.path.utf8)
            guard offset <= UInt32.max, name.count <= UInt16.max else { throw ZipError.tooLarge(entry.path) }

            var file: OpenFile?
            defer { if let file { close(file.descriptor) } }
            let size: Int
            switch entry.source {
            case .none: size = 0
            case .data(let data): size = data.count
            case .file(let url):
                let opened = try openFile(url, name: entry.path, limits: limits)
                file = opened
                size = opened.size
            }
            guard size <= limits.maxFileBytes else { throw ZipError.tooLarge(entry.path) }
            payloadTotal += size
            guard payloadTotal <= limits.maxTotalBytes else { throw ZipError.tooLarge(entry.path) }

            // Pass 1: the checksum. The local header carries it, so it has to be known before the payload goes out.
            var crcState = CRC32.initial
            switch entry.source {
            case .none: break
            case .data(let data): data.withUnsafeBytes { crcState = CRC32.update(crcState, $0) }
            case .file: _ = try forEachChunk(of: file!) { crcState = CRC32.update(crcState, $0) }
            }
            let crc = CRC32.finish(crcState)

            var header = Data()
            header.append(le32: 0x04034b50)
            header.append(le16: versionNeeded); header.append(le16: utf8Flag); header.append(le16: 0)
            header.append(le16: dosTime); header.append(le16: dosDate)
            header.append(le32: crc); header.append(le32: UInt32(size)); header.append(le32: UInt32(size))
            header.append(le16: UInt16(name.count)); header.append(le16: 0)
            header.append(name)
            try handle.write(contentsOf: header)

            // Pass 2: the payload, checksummed again so a file edited between the passes can't yield a corrupt archive.
            switch entry.source {
            case .none: break
            case .data(let data): try handle.write(contentsOf: data)
            case .file:
                var copyState = CRC32.initial
                let copied = try forEachChunk(of: file!) { chunk in
                    copyState = CRC32.update(copyState, chunk)
                    try handle.write(contentsOf: Data(chunk))
                }
                guard copied == size, CRC32.finish(copyState) == crc else { throw ZipError.changedWhileReading(entry.path) }
            }

            central.append(le32: 0x02014b50)
            central.append(le16: versionMadeBy); central.append(le16: versionNeeded)
            central.append(le16: utf8Flag); central.append(le16: 0)
            central.append(le16: dosTime); central.append(le16: dosDate)
            central.append(le32: crc); central.append(le32: UInt32(size)); central.append(le32: UInt32(size))
            central.append(le16: UInt16(name.count)); central.append(le16: 0); central.append(le16: 0)
            central.append(le16: 0); central.append(le16: 0)
            central.append(le32: (UInt32(entry.mode) << 16) | (entry.isDirectory ? msdosDirectoryAttribute : 0))
            central.append(le32: UInt32(offset))
            central.append(name)

            offset += UInt64(header.count) + UInt64(size)
        }
        guard offset + UInt64(central.count) <= UInt32.max else { throw ZipError.tooLarge("archive") }
        var end = Data()
        end.append(le32: 0x06054b50)
        end.append(le16: 0); end.append(le16: 0)
        end.append(le16: UInt16(entries.count)); end.append(le16: UInt16(entries.count))
        end.append(le32: UInt32(central.count)); end.append(le32: UInt32(offset))
        end.append(le16: 0)
        try handle.write(contentsOf: central)
        try handle.write(contentsOf: end)
    }
}

/// Size ceilings for an archive, kept under the 4 GiB a non-ZIP64 zip can address.
public struct ZipLimits: Equatable, Sendable {
    public let maxFileBytes: Int
    public let maxTotalBytes: Int

    public init(maxFileBytes: Int, maxTotalBytes: Int) {
        self.maxFileBytes = maxFileBytes
        self.maxTotalBytes = maxTotalBytes
    }

    /// What an exported app may weigh: 200 MB per file, 500 MB in all.
    public static let export = ZipLimits(maxFileBytes: 200 * 1_024 * 1_024, maxTotalBytes: 500 * 1_024 * 1_024)

    /// What a shared project's source may weigh: 50 MB in all.
    public static let source = ZipLimits(maxFileBytes: 50 * 1_024 * 1_024, maxTotalBytes: 50 * 1_024 * 1_024)
}

public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
    }

    /// Running state for `update`; `finish` turns it into the checksum.
    public static let initial = ~UInt32(0)

    public static func update(_ state: UInt32, _ bytes: UnsafeRawBufferPointer) -> UInt32 {
        table.withUnsafeBufferPointer { table in
            var crc = state
            for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
            return crc
        }
    }

    public static func finish(_ state: UInt32) -> UInt32 { ~state }

    public static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { finish(update(initial, $0)) }
    }
}

private extension Data {
    mutating func append(le16 v: UInt16) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func append(le32 v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}
