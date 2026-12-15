import Foundation

/// Writes zips byte by byte, so tests can make archives `ZipWriter` refuses to: traversal names, symlink modes,
/// encrypted flags and sizes that lie.
struct HostileZip {
    struct Entry {
        var name: String
        var data: [UInt8] = []
        var deflate = false
        var mode: UInt32 = 0o100644
        var flags: UInt16 = 0
        /// Overrides the uncompressed size written to both headers.
        var declaredSize: Int?
    }

    private(set) var entries: [Entry] = []

    mutating func add(_ entry: Entry) { entries.append(entry) }
    mutating func file(_ name: String, _ text: String = "x") { add(Entry(name: name, data: Array(text.utf8))) }

    func bytes() -> [UInt8] {
        var out: [UInt8] = []
        var central: [UInt8] = []
        for entry in entries {
            let name = Array(entry.name.utf8)
            let payload = entry.deflate ? GzipBuilder.deflate(entry.data) : entry.data
            let crc = GzipBuilder.crc32(entry.data)
            let size = entry.declaredSize ?? entry.data.count
            let method: UInt16 = entry.deflate ? 8 : 0
            let offset = out.count
            out += le32(0x0403_4B50) + le16(20) + le16(entry.flags) + le16(method) + le16(0) + le16(0)
                + le32(crc) + le32(UInt32(payload.count)) + le32(UInt32(size)) + le16(UInt16(name.count)) + le16(0) + name + payload
            central += le32(0x0201_4B50) + le16(0x031E) + le16(20) + le16(entry.flags) + le16(method) + le16(0) + le16(0)
                + le32(crc) + le32(UInt32(payload.count)) + le32(UInt32(size)) + le16(UInt16(name.count)) + le16(0) + le16(0)
                + le16(0) + le16(0) + le32(entry.mode << 16) + le32(UInt32(offset)) + name
        }
        let directoryOffset = out.count
        out += central
        out += le32(0x0605_4B50) + le16(0) + le16(0) + le16(UInt16(entries.count)) + le16(UInt16(entries.count))
            + le32(UInt32(central.count)) + le32(UInt32(directoryOffset)) + le16(0)
        return out
    }

    func write(in dir: URL, name: String = "in.zip") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try Data(bytes()).write(to: url)
        return url
    }

    private func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
    private func le32(_ v: UInt32) -> [UInt8] { le16(UInt16(v & 0xFFFF)) + le16(UInt16(v >> 16)) }
}
