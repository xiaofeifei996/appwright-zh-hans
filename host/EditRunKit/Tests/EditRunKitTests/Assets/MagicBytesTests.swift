import Testing
import Foundation
@testable import EditRunKit

private func bytes(_ values: [UInt8], pad: Int = 16) -> Data { Data(values + [UInt8](repeating: 0, count: max(0, pad - values.count))) }
private func ascii(_ text: String) -> [UInt8] { Array(text.utf8) }
private func ftyp(_ brand: String) -> Data { bytes([0, 0, 0, 0x18] + ascii("ftyp" + brand)) }
private func riff(_ form: String) -> Data { bytes(ascii("RIFF") + [0, 0, 0, 0] + ascii(form)) }

@Suite struct MagicBytesTests {
    private static let cases: [(ext: String, good: Data, bad: Data)] = [
        ("png", bytes([0x89, 0x50, 0x4E, 0x47]), bytes([0xFF, 0xD8, 0xFF])),
        ("jpg", bytes([0xFF, 0xD8, 0xFF, 0xE0]), bytes([0x89, 0x50, 0x4E, 0x47])),
        ("jpeg", bytes([0xFF, 0xD8, 0xFF, 0xE1]), bytes(ascii("GIF89a"))),
        ("gif", bytes(ascii("GIF89a")), bytes([0x89, 0x50, 0x4E, 0x47])),
        ("webp", riff("WEBP"), riff("WAVE")),
        ("wav", riff("WAVE"), riff("WEBP")),
        ("heic", ftyp("heic"), ftyp("isom")),
        ("mp4", ftyp("isom"), bytes(ascii("RIFF"))),
        ("m4a", ftyp("M4A "), bytes(ascii("ID3"))),
        ("mov", ftyp("qt  "), bytes(ascii("RIFF"))),
        ("mp3", bytes(ascii("ID3")), bytes(ascii("RIFF"))),
        ("caf", bytes(ascii("caff")), bytes(ascii("RIFF"))),
        ("pdf", bytes(ascii("%PDF-1.7")), bytes(ascii("<html>"))),
    ]

    @Test(arguments: cases)
    func eachCheckedExtensionAcceptsItsSignatureAndRejectsAnother(ext: String, good: Data, bad: Data) {
        #expect(MagicBytes.matches(extension: ext, prefix: good))
        #expect(!MagicBytes.matches(extension: ext, prefix: bad))
        #expect(MagicBytes.matches(extension: ext.uppercased(), prefix: good))
    }

    @Test func mp3AcceptsAFrameSyncAndMovAcceptsAnAtomHeader() {
        #expect(MagicBytes.matches(extension: "mp3", prefix: bytes([0xFF, 0xFB, 0x90])))
        #expect(MagicBytes.matches(extension: "mp3", prefix: bytes([0xFF, 0xE3, 0x00])))
        #expect(!MagicBytes.matches(extension: "mp3", prefix: bytes([0xFF, 0x1B, 0x00])))
        #expect(MagicBytes.matches(extension: "mov", prefix: bytes([0, 0, 0, 8] + ascii("moov"))))
    }

    @Test func aTooShortPrefixDoesNotMatch() {
        #expect(!MagicBytes.matches(extension: "png", prefix: Data([0x89])))
        #expect(!MagicBytes.matches(extension: "webp", prefix: Data(ascii("RIFF"))))
    }

    @Test func textFontAndModelFilesAreUnchecked() {
        for ext in ["json", "txt", "csv", "md", "ttf", "otf", "mlmodel"] {
            #expect(MagicBytes.matches(extension: ext, prefix: Data()))
        }
    }
}
