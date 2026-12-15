import Foundation

/// Cleans the home-screen name the agent proposes with `set_app_icon`.
public enum AgentAppName {
    public static let maxLength = 14
    private static let quotes: Set<Character> = ["\"", "'", "`", "“", "”", "‘", "’", "„", "«", "»"]

    /// The name trimmed, without quotes or emoji, whitespace collapsed, and cut to `maxLength` on a word boundary
    /// (a single longer word is cut at the limit). Nil when nothing is left.
    public static func clean(_ raw: String) -> String? {
        let kept = String(raw.unicodeScalars.filter { !isEmoji($0) }.map(Character.init).filter { !quotes.contains($0) })
        let words = kept.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return nil }
        var name = ""
        for word in words {
            let next = name.isEmpty ? String(word) : name + " " + word
            if next.count > maxLength { break }
            name = next
        }
        if name.isEmpty { name = String(words[0].prefix(maxLength)) }
        return name
    }

    private static func isEmoji(_ scalar: Unicode.Scalar) -> Bool {
        let p = scalar.properties
        return p.isEmojiPresentation || (p.isEmoji && scalar.value > 0x2000) || scalar.value == 0xFE0F || scalar.value == 0x200D
    }
}
