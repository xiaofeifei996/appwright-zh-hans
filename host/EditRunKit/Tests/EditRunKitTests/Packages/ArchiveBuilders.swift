import Compression
import Foundation
@testable import EditRunKit

/// Builds ustar/pax tar streams by hand so tests can produce hostile archives that real `tar` refuses to write.
struct TarBuilder {
    private(set) var bytes = [UInt8]()

    enum Kind: UInt8 { case file = 0x30, hardLink = 0x31, symlink = 0x32, character = 0x33, block = 0x34, directory = 0x35, fifo = 0x36, pax = 0x78, globalPax = 0x67, gnuLongName = 0x4C }

    mutating func add(_ path: String, _ content: String = "", kind: Kind = .file, linkName: String = "", prefix: String = "",
                      corruptChecksum: Bool = false, magic: [UInt8] = Array("ustar".utf8) + [0, 0x30, 0x30]) {
        add(path, Array(content.utf8), kind: kind, linkName: linkName, prefix: prefix, corruptChecksum: corruptChecksum, magic: magic)
    }

    mutating func add(_ path: String, _ content: [UInt8], kind: Kind = .file, linkName: String = "", prefix: String = "",
                      corruptChecksum: Bool = false, magic: [UInt8] = Array("ustar".utf8) + [0, 0x30, 0x30]) {
        var header = [UInt8](repeating: 0, count: 512)
        func put(_ text: String, at offset: Int, max: Int) { for (i, b) in text.utf8.prefix(max).enumerated() { header[offset + i] = b } }
        func octal(_ value: Int, at offset: Int, width: Int) { put(String(format: "%0\(width - 1)o", value), at: offset, max: width - 1) }
        put(path, at: 0, max: 100)
        octal(0o644, at: 100, width: 8); octal(0, at: 108, width: 8); octal(0, at: 116, width: 8)
        octal(content.count, at: 124, width: 12); octal(0, at: 136, width: 12)
        header[156] = kind.rawValue
        put(linkName, at: 157, max: 100)
        for (i, b) in magic.enumerated() { header[257 + i] = b }
        put(prefix, at: 345, max: 155)
        for i in 148..<156 { header[i] = 0x20 }
        let sum = header.reduce(0) { $0 + Int($1) } + (corruptChecksum ? 1 : 0)
        put(String(format: "%06o", sum), at: 148, max: 6)
        header[154] = 0; header[155] = 0x20
        bytes += header + content + [UInt8](repeating: 0, count: (512 - content.count % 512) % 512)
    }

    /// A pax extended header (`x`) carrying `records`, e.g. `["path": "a/b"]`.
    mutating func addPax(_ records: [String: String], global: Bool = false) {
        var body = ""
        for (key, value) in records.sorted(by: { $0.key < $1.key }) {
            let payload = " \(key)=\(value)\n"
            var length = payload.utf8.count + 1
            while "\(length)".count + payload.utf8.count != length { length = "\(length)".count + payload.utf8.count }
            body += "\(length)\(payload)"
        }
        add("PaxHeader", body, kind: global ? .globalPax : .pax)
    }

    /// `sizeField` replaces the size column verbatim, for malformed-size cases.
    mutating func addRawSize(_ path: String, sizeField: [UInt8]) {
        add(path, "")
        let start = bytes.count - 512
        for (i, b) in sizeField.enumerated() { bytes[start + 124 + i] = b }
        for i in 148..<156 { bytes[start + i] = 0x20 }
        let sum = bytes[start..<(start + 512)].reduce(0) { $0 + Int($1) }
        for (i, b) in String(format: "%06o", sum).utf8.enumerated() { bytes[start + 148 + i] = b }
        bytes[start + 154] = 0
    }

    func finished(withEndBlocks: Bool = true) -> [UInt8] { bytes + (withEndBlocks ? [UInt8](repeating: 0, count: 1024) : []) }
}

enum GzipBuilder {
    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var table = [UInt32](repeating: 0, count: 256)
        for n in 0..<256 { var c = UInt32(n); for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }; table[n] = c }
        return ~bytes.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) }
    }

    static func deflate(_ input: [UInt8]) -> [UInt8] {
        // COMPRESSION_ZLIB is raw deflate. Size the buffer for incompressible input too.
        var out = [UInt8](repeating: 0, count: input.count + input.count / 100 + 1024)
        let n = compression_encode_buffer(&out, out.count, input, input.count, nil, COMPRESSION_ZLIB)
        return Array(out.prefix(n))
    }

    static func gzip(_ input: [UInt8], extraHeader: [UInt8]? = nil, name: String? = nil, crc: UInt32? = nil, size: UInt32? = nil) -> [UInt8] {
        var flags: UInt8 = 0
        if extraHeader != nil { flags |= 0x04 }
        if name != nil { flags |= 0x08 }
        var out: [UInt8] = [0x1F, 0x8B, 8, flags, 0, 0, 0, 0, 0, 3]
        if let extraHeader { out += [UInt8(extraHeader.count & 0xFF), UInt8(extraHeader.count >> 8)] + extraHeader }
        if let name { out += Array(name.utf8) + [0] }
        out += deflate(input)
        let c = crc ?? crc32(input), s = size ?? UInt32(truncatingIfNeeded: input.count)
        out += withUnsafeBytes(of: c.littleEndian) { Array($0) } + withUnsafeBytes(of: s.littleEndian) { Array($0) }
        return out
    }

    static func tarGz(_ tar: [UInt8]) -> [UInt8] { gzip(tar) }
}

func makeScratchDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("pkgtest-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

func writeArchive(_ bytes: [UInt8], in dir: URL, name: String = "a.tar.gz") throws -> URL {
    let url = dir.appendingPathComponent(name)
    try Data(bytes).write(to: url)
    return url
}

/// Relative paths of every regular file under `root`, sorted.
func listFiles(_ root: URL) -> [String] {
    let fm = FileManager.default
    let resolved = root.resolvingSymlinksInPath()
    guard let walker = fm.enumerator(at: resolved, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
    var files: [String] = []
    for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
        files.append(String(url.resolvingSymlinksInPath().path.dropFirst(resolved.path.count + 1)))
    }
    return files.sorted()
}
