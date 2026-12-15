import Foundation

/// A light check that a download's first bytes fit its extension, for images, audio, video and PDFs. Text, fonts and
/// Core ML models are unchecked.
public enum MagicBytes {
    /// How many leading bytes `matches` needs.
    public static let prefixLength = 16

    public static func matches(extension ext: String, prefix: Data) -> Bool {
        let b = [UInt8](prefix.prefix(prefixLength))
        func at(_ offset: Int, _ text: String) -> Bool {
            let t = Array(text.utf8)
            return b.count >= offset + t.count && Array(b[offset..<offset + t.count]) == t
        }
        switch ext.lowercased() {
        case "png": return b.starts(with: [0x89, 0x50, 0x4E, 0x47])
        case "jpg", "jpeg": return b.starts(with: [0xFF, 0xD8, 0xFF])
        case "gif": return at(0, "GIF8")
        case "webp": return at(0, "RIFF") && at(8, "WEBP")
        case "wav": return at(0, "RIFF") && at(8, "WAVE")
        case "heic": return at(4, "ftyp") && ["heic", "heix", "mif1", "msf1", "hevc"].contains { at(8, $0) }
        case "mp4", "m4a": return at(4, "ftyp")
        case "mov": return at(4, "ftyp") || ["moov", "mdat", "wide", "free"].contains { at(4, $0) }
        case "mp3": return at(0, "ID3") || (b.count >= 2 && b[0] == 0xFF && b[1] & 0xE0 == 0xE0)
        case "caf": return at(0, "caff")
        case "pdf": return at(0, "%PDF")
        default: return true
        }
    }

    /// What the extension promises, for the error message: "a PNG".
    public static func expectation(extension ext: String) -> String {
        switch ext.lowercased() {
        case "png": "a PNG"
        case "jpg", "jpeg": "a JPEG"
        case "gif": "a GIF"
        case "webp": "a WebP image"
        case "wav": "a WAV file"
        case "heic": "a HEIC image"
        case "mp4": "an MP4 video"
        case "m4a": "an M4A audio file"
        case "mov": "a QuickTime video"
        case "mp3": "an MP3 file"
        case "caf": "a CAF audio file"
        case "pdf": "a PDF"
        default: "a \(ext) file"
        }
    }
}
