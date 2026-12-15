import Foundation

/// Port of `add_arm64_to_tbd_targets` (scripts/make-sdk-slice.py): iPhoneOS 27.2 .tbd files
/// list only arm64e-ios / arm64e.x1-ios targets. Drop arm64e.x1 and give every arm64e-ios list
/// an arm64-ios twin. A "list" is `[ … ]` with no nested brackets whose text contains "-ios",
/// exactly as the Python regex `\[([^\[\]]*-ios[^\[\]]*)\]` matches it.
///
/// Scans UTF-8 bytes, so a multi-megabyte .tbd costs one output buffer, not a scalar array:
/// "[", "]" and "-ios" are ASCII and never occur inside a multi-byte sequence. Only each list's
/// body is decoded, so tokens strip the way Python's str.strip does ("\r\n" included).
enum TBDTransform {
    private static let open = UInt8(ascii: "["), close = UInt8(ascii: "]")
    private static let ios = Array("-ios".utf8)

    /// Nil when a list's body isn't valid UTF-8.
    static func addArm64Targets(_ input: Data) -> Data? {
        input.withUnsafeBytes { raw -> Data? in
            let bytes = raw.bindMemory(to: UInt8.self)
            var out = Data(capacity: bytes.count + bytes.count / 16)
            var pos = 0, copied = 0
            while pos < bytes.count {
                guard bytes[pos] == open, let end = listEnd(bytes, from: pos + 1) else { pos += 1; continue }
                let body = UnsafeBufferPointer(rebasing: bytes[(pos + 1)..<end])
                guard contains(body, ios) else { pos += 1; continue }
                guard let text = String(bytes: body, encoding: .utf8) else { return nil }
                out.append(UnsafeBufferPointer(rebasing: bytes[copied..<pos]))
                out.append(contentsOf: rewrite(text).utf8)
                pos = end + 1
                copied = pos
            }
            out.append(UnsafeBufferPointer(rebasing: bytes[copied..<bytes.count]))
            return out
        }
    }

    static func addArm64Targets(_ text: String) -> String {
        addArm64Targets(Data(text.utf8)).map { String(decoding: $0, as: UTF8.self) } ?? text
    }

    /// Index of the "]" closing a bracket-free list starting at `from`, or nil if a "[" comes first.
    private static func listEnd(_ s: UnsafeBufferPointer<UInt8>, from: Int) -> Int? {
        var i = from
        while i < s.count {
            if s[i] == close { return i }
            if s[i] == open { return nil }
            i += 1
        }
        return nil
    }

    private static func contains(_ haystack: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool {
        guard haystack.count >= needle.count else { return false }
        return (0...(haystack.count - needle.count)).contains { start in
            needle.indices.allSatisfy { haystack[start + $0] == needle[$0] }
        }
    }

    private static func rewrite(_ body: String) -> String {
        var tokens = body.split(separator: ",", omittingEmptySubsequences: false)
            .map { pythonStrip(String($0)) }
            .filter { !$0.isEmpty && !$0.hasPrefix("arm64e.x1-") }
        if tokens.contains("arm64e-ios") && !tokens.contains("arm64-ios") { tokens.insert("arm64-ios", at: 0) }
        return "[ " + tokens.joined(separator: ", ") + " ]"
    }

    private static func pythonStrip(_ s: String) -> String {
        let scalars = s.unicodeScalars
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
              let last = scalars.lastIndex(where: { !$0.properties.isWhitespace }) else { return "" }
        return String(scalars[first...last])
    }
}
