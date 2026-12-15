import Foundation
import Testing
@testable import EditRunKit

/// Builds a minimal arm64 Mach-O: header, optional LC_CODE_SIGNATURE, then `text` and the signature blob.
private func makeMachO(text: [UInt8], signature: [UInt8]?) -> Data {
    func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * UInt32($0))) & 0xff) } }
    let headerSize = 32
    let cmdSize = signature == nil ? 0 : 16
    let textOffset = headerSize + cmdSize
    let sigOffset = textOffset + text.count
    var d = [UInt8]()
    d += le32(0xfeedfacf)            // MH_MAGIC_64
    d += le32(0x0100000c)            // CPU_TYPE_ARM64
    d += le32(0)                     // cpusubtype
    d += le32(2)                     // MH_EXECUTE
    d += le32(signature == nil ? 0 : 1)  // ncmds
    d += le32(UInt32(cmdSize))       // sizeofcmds
    d += le32(0)                     // flags
    d += le32(0)                     // reserved
    if let signature {
        d += le32(0x1d)              // LC_CODE_SIGNATURE
        d += le32(16)
        d += le32(UInt32(sigOffset))
        d += le32(UInt32(signature.count))
    }
    d += text
    if let signature { d += signature }
    return Data(d)
}

struct MachOHashTests {
    @Test func signatureBytesDoNotAffectHash() throws {
        let a = makeMachO(text: [1, 2, 3, 4], signature: [9, 9, 9, 9, 9, 9, 9, 9])
        let b = makeMachO(text: [1, 2, 3, 4], signature: [7, 6, 5, 4, 3, 2, 1, 0, 1, 1, 1])
        #expect(try MachOHash.sha256(excludingCodeSignature: a) == MachOHash.sha256(excludingCodeSignature: b))
    }

    @Test func textChangeChangesHash() throws {
        let a = makeMachO(text: [1, 2, 3, 4], signature: [9, 9, 9, 9])
        let b = makeMachO(text: [1, 2, 3, 5], signature: [9, 9, 9, 9])
        #expect(try MachOHash.sha256(excludingCodeSignature: a) != MachOHash.sha256(excludingCodeSignature: b))
    }

    @Test func withoutSignatureCommandHashesWholeFile() throws {
        let m = makeMachO(text: [1, 2, 3, 4], signature: nil)
        let expected = MachOHash.hex(MachOHash.digest(m))
        #expect(try MachOHash.sha256(excludingCodeSignature: m) == expected)
    }

    @Test func rejectsTruncatedAndNonMachO() {
        #expect(throws: MachOHash.Error.self) { try MachOHash.sha256(excludingCodeSignature: Data([1, 2, 3])) }
        #expect(throws: MachOHash.Error.self) {
            try MachOHash.sha256(excludingCodeSignature: Data(repeating: 0, count: 64))
        }
        let truncated = makeMachO(text: [1, 2], signature: [1, 2]).prefix(36)
        #expect(throws: MachOHash.Error.self) { try MachOHash.sha256(excludingCodeSignature: Data(truncated)) }
    }

    @Test func signatureOffsetBeyondFileThrows() {
        var m = makeMachO(text: [1, 2, 3, 4], signature: [1, 2])
        m = Data(m.prefix(m.count - 10))  // signature dataoff now points past EOF
        #expect(throws: MachOHash.Error.self) { try MachOHash.sha256(excludingCodeSignature: m) }
    }
}
