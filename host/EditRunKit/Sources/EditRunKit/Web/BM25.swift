import Foundation

/// Okapi BM25 over a handful of in-memory chunks (k1 1.2, b 0.75), enough to pick the parts of one page that answer a query.
enum BM25 {
    static let k1 = 1.2
    static let b = 0.75

    private static let stopwords: Set<String> = [
        "a", "an", "and", "are", "as", "at", "be", "but", "by", "for", "from", "has", "have", "how", "in", "is", "it", "its", "of",
        "on", "or", "that", "the", "this", "to", "was", "what", "when", "where", "which", "who", "will", "with", "you", "your",
    ]

    /// Lowercase words with a light plural stem, stopwords dropped.
    static func tokens(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.compactMap { word in
            let word = String(word)
            guard !stopwords.contains(word) else { return nil }
            return stem(word)
        }
    }

    private static func stem(_ word: String) -> String {
        guard word.count > 2, word.hasSuffix("s"), !word.hasSuffix("ss"), !word.hasSuffix("us") else { return word }
        return String(word.dropLast())
    }

    /// Chunks that share at least one query word, best first. Chunks with no match are left out.
    static func rank(query: String, chunks: [String]) -> [(index: Int, score: Double)] {
        let queryTerms = Set(tokens(query))
        guard !queryTerms.isEmpty, !chunks.isEmpty else { return [] }
        let documents = chunks.map(tokens)
        let average = max(1, Double(documents.reduce(0) { $0 + $1.count }) / Double(documents.count))
        var frequency: [String: Int] = [:]
        for document in documents { for term in Set(document) where queryTerms.contains(term) { frequency[term, default: 0] += 1 } }
        let count = Double(documents.count)

        var ranked: [(index: Int, score: Double)] = []
        for (index, document) in documents.enumerated() {
            var counts: [String: Int] = [:]
            for term in document where queryTerms.contains(term) { counts[term, default: 0] += 1 }
            var score = 0.0
            for (term, tf) in counts {
                let n = Double(frequency[term] ?? 0)
                let idf = log(1 + (count - n + 0.5) / (n + 0.5))
                let tf = Double(tf)
                score += idf * tf * (k1 + 1) / (tf + k1 * (1 - b + b * Double(document.count) / average))
            }
            if score > 0 { ranked.append((index, score)) }
        }
        return ranked.sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
    }
}
