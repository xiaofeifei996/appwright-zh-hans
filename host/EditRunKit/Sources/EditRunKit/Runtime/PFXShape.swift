import Foundation

/// A structural pre-check that tells "not a p12 at all" from "a p12 the signer couldn't open".
/// A PFX is a DER `SEQUENCE` whose first element is `INTEGER 3` (the PKCS#12 version). The signer still decides.
public enum PFXShape {
    public static func looksLikePFX(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(16))
        guard bytes.count >= 2, bytes[0] == 0x30 else { return false }
        let lengthByte = Int(bytes[1])
        var contentStart = 2
        var declared: Int?
        if lengthByte < 0x80 {
            declared = lengthByte
        } else if lengthByte == 0x80 {
            declared = nil // BER indefinite length
        } else {
            let lengthBytes = lengthByte & 0x7f
            guard lengthBytes <= 4, bytes.count >= 2 + lengthBytes else { return false }
            declared = bytes[2..<(2 + lengthBytes)].reduce(0) { $0 << 8 | Int($1) }
            contentStart += lengthBytes
        }
        if let declared, declared > data.count - contentStart { return false }
        guard bytes.count >= contentStart + 3 else { return false }
        return Array(bytes[contentStart..<(contentStart + 3)]) == [0x02, 0x01, 0x03]
    }
}
