import Foundation

public enum AgentProjectName {
    public static let fallback = "Agent App"
    public static let maxLength = 20
    private static let wordCount = 3

    /// Names a new agent project from its prompt: the first few meaningful words, title-cased, unique among `existing`.
    public static func derive(_ prompt: String, existing: [String]) -> String {
        let base = baseName(from: prompt)
        let taken = Set(existing.map { $0.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        for n in 2... {
            let suffix = " \(n)"
            let candidate = trimmed(base, to: maxLength - suffix.count) + suffix
            if !taken.contains(candidate.lowercased()) { return candidate }
        }
        fatalError("unreachable")
    }

    /// Articles and descriptive filler that add nothing to a project name.
    private static let fillerWords: Set<String> = ["a", "an", "the", "simple", "small", "app", "that", "with",
                                                   "for", "where", "and", "i", "my", "beautifully", "beautiful", "designed",
                                                   "nicely", "nice", "clean", "modern", "basic", "little", "cool", "fun",
                                                   "great", "well", "using", "please"]
    /// Once the name has a word, these start the description of the app rather than its name.
    private static let connectors: Set<String> = ["with", "that", "for", "where"]
    private static let clauseSeparators: Set<Character> = [",", ";", ":", ".", "!", "?", "—", "\n"]

    /// The first clause with any real words gives the name: filler dropped, cut at a connector, first few words.
    private static func baseName(from prompt: String) -> String {
        for clause in prompt.split(whereSeparator: { clauseSeparators.contains($0) }) {
            var picked: [String] = []
            for word in clause.split(whereSeparator: { !($0.isLetter || ($0.isNumber && $0.isASCII)) }) {
                let lowered = word.lowercased()
                if connectors.contains(lowered), !picked.isEmpty { break }
                if fillerWords.contains(lowered) { continue }
                picked.append(word.prefix(1).uppercased() + word.dropFirst())
                if picked.count == wordCount { break }
            }
            let name = trimmed(picked.joined(separator: " "), to: maxLength)
            if !name.isEmpty { return name }
        }
        return fallback
    }

    /// `text` cut to `limit` characters by dropping whole trailing words; a single word longer than `limit` is kept whole.
    private static func trimmed(_ text: String, to limit: Int) -> String {
        var words = text.split(separator: " ")
        while words.count > 1, words.joined(separator: " ").count > limit { words.removeLast() }
        return words.joined(separator: " ")
    }
}
