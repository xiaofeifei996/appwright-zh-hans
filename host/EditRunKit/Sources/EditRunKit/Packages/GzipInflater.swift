import Compression
import Foundation

/// Inflates one gzip member (RFC 1952) in a stream of chunks, checking CRC-32 and ISIZE, and refusing trailing members.
/// The output cap is counted as bytes are produced, so a bomb stops mid-stream.
///
/// Compression's decoder reads ahead and reports all input consumed, so the member's end can't be found from it. The
/// trailer is therefore the file's last 8 bytes, and a second appended member fails the CRC check.
enum GzipInflater {
    private static let chunk = 64 << 10

    static func inflate(_ data: Data, maxOutput: Int, sink: (Data) throws -> Void) throws {
        let bytes = [UInt8](data)
        let bodyStart = try headerLength(bytes)
        guard bytes.count >= bodyStart + 8 else { throw PackageArchiveError.truncated }

        var stream = compression_stream(dst_ptr: UnsafeMutablePointer<UInt8>(bitPattern: 1)!, dst_size: 0,
                                        src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw PackageArchiveError.io("the decompressor couldn't start")
        }
        defer { compression_stream_destroy(&stream) }

        var out = [UInt8](repeating: 0, count: chunk)
        var crc = GzipCRC32()
        var total = 0
                try bytes.withUnsafeBufferPointer { input in
            stream.src_ptr = input.baseAddress!.advanced(by: bodyStart)
            stream.src_size = input.count - 8 - bodyStart
            while true {
                let (status, produced) = out.withUnsafeMutableBufferPointer { buffer -> (compression_status, Int) in
                    stream.dst_ptr = buffer.baseAddress!
                    stream.dst_size = buffer.count
                    let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    return (status, buffer.count - stream.dst_size)
                }
                if produced > 0 {
                    total += produced
                    if total > maxOutput { throw PackageArchiveError.tooLarge }
                    crc.update(out, count: produced)
                    try sink(Data(out[0..<produced]))
                }
                switch status {
                case COMPRESSION_STATUS_END:
                    return
                case COMPRESSION_STATUS_OK:
                    // No progress with all input supplied means the deflate stream is cut short.
                    if produced == 0 && stream.src_size == 0 { throw PackageArchiveError.truncated }
                default:
                    throw PackageArchiveError.corrupt("the deflate stream is invalid")
                }
            }
        }
        let trailer = bytes.count - 8
        func word(_ offset: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(bytes[offset + $1]) << UInt32(8 * $1) } }
        guard word(trailer) == crc.value else { throw PackageArchiveError.corrupt("checksum mismatch") }
        guard word(trailer + 4) == UInt32(truncatingIfNeeded: total) else { throw PackageArchiveError.corrupt("size mismatch") }
    }

    /// Bytes before the deflate stream: the fixed header plus whichever optional fields FLG announces.
    static func headerLength(_ b: [UInt8]) throws -> Int {
        guard b.count >= 10, b[0] == 0x1F, b[1] == 0x8B else { throw PackageArchiveError.notGzip }
        guard b[2] == 8 else { throw PackageArchiveError.unsupportedGzip("compression method \(b[2])") }
        let flags = b[3]
        guard flags & 0xE0 == 0 else { throw PackageArchiveError.unsupportedGzip("reserved flags") }
        var i = 10
        if flags & 0x04 != 0 {
            guard b.count >= i + 2 else { throw PackageArchiveError.truncated }
            i += 2 + Int(b[i]) + Int(b[i + 1]) << 8
        }
        for flag: UInt8 in [0x08, 0x10] where flags & flag != 0 {
            guard let end = b[min(i, b.count)...].firstIndex(of: 0) else { throw PackageArchiveError.truncated }
            i = end + 1
        }
        if flags & 0x02 != 0 { i += 2 }
        guard i <= b.count else { throw PackageArchiveError.truncated }
        return i
    }
}

/// CRC-32 (IEEE, reflected), table built once.
struct GzipCRC32 {
    private static let table: [UInt32] = (0..<256).map { n in
        (0..<8).reduce(UInt32(n)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }
    private var state = ~UInt32(0)
    var value: UInt32 { ~state }

    mutating func update(_ bytes: UnsafeRawBufferPointer) {
        for byte in bytes { state = Self.table[Int((state ^ UInt32(byte)) & 0xFF)] ^ (state >> 8) }
    }

    mutating func update(_ bytes: [UInt8], count: Int) {
        for i in 0..<count { state = Self.table[Int((state ^ UInt32(bytes[i])) & 0xFF)] ^ (state >> 8) }
    }
}
