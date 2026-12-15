import CryptoKit
import Foundation

/// SHA-256 of a thin little-endian 64-bit Mach-O with the code signature left out, so two
/// links that differ only in ad-hoc signature bytes (or the signature's location) compare equal.
public enum MachOHash {
    public enum Error: Swift.Error, Equatable {
        case tooShort
        case notMachO
        case truncated
    }

    private static let magic64: UInt32 = 0xfeedfacf
    private static let headerSize = 32
    private static let lcCodeSignature: UInt32 = 0x1d

    public static func sha256(excludingCodeSignature data: Data) throws -> String {
        let bytes = [UInt8](data)
        guard bytes.count >= headerSize else { throw Error.tooShort }
        guard le32(bytes, 0) == magic64 else { throw Error.notMachO }
        let commandCount = Int(le32(bytes, 16))
        let commandsEnd = headerSize + Int(le32(bytes, 20))
        guard commandsEnd <= bytes.count else { throw Error.truncated }

        var offset = headerSize
        for _ in 0..<commandCount {
            guard offset + 8 <= commandsEnd else { throw Error.truncated }
            let command = le32(bytes, offset)
            let size = Int(le32(bytes, offset + 4))
            guard size >= 8, offset + size <= commandsEnd else { throw Error.truncated }
            if command == lcCodeSignature {
                guard size >= 16 else { throw Error.truncated }
                let dataOffset = Int(le32(bytes, offset + 8))
                guard dataOffset >= commandsEnd, dataOffset <= bytes.count else { throw Error.truncated }
                var hashed = Array(bytes[0..<dataOffset])
                for i in (offset + 8)..<(offset + 16) { hashed[i] = 0 }
                return hex(digest(Data(hashed)))
            }
            offset += size
        }
        return hex(digest(data))
    }

    /// Plain SHA-256 of all bytes (for `out.o`, which carries no signature).
    public static func sha256Hex(of data: Data) -> String { hex(digest(data)) }

    static func digest(_ data: Data) -> [UInt8] { Array(SHA256.hash(data: data)) }
    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    private static func le32(_ b: [UInt8], _ at: Int) -> UInt32 {
        UInt32(b[at]) | UInt32(b[at + 1]) << 8 | UInt32(b[at + 2]) << 16 | UInt32(b[at + 3]) << 24
    }
}
