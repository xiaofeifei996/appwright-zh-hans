import Foundation

/// Pure title helpers: the plain fallback, the cleanup applied to model output, and the text a titler is given.
public enum ChatTitle {
    public static let maxLength = 40
    /// The longest title a user can type when renaming a chat.
    public static let maxUserLength = 60
    public static let untitled = "Untitled Chat"
    /// How much of the first prompt and of the summary a titler is given.
    public static let summaryLimit = 1_000

    /// The first non-empty line of the prompt, cut to `maxLength` at a word boundary.
    public static func fallback(prompt: String) -> String {
        let line = prompt.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let line else { return untitled }
        return cut(line, to: maxLength)
    }

    /// Model output without quotes and punctuation, whitespace collapsed, capped at `maxLength`; nil if nothing is left.
    public static func sanitize(modelOutput: String) -> String? {
        let kept = modelOutput.unicodeScalars.filter { scalar in
            !CharacterSet.punctuationCharacters.contains(scalar) && !CharacterSet.symbols.contains(scalar)
        }
        let words = String(String.UnicodeScalarView(kept)).split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return nil }
        return cut(words.joined(separator: " "), to: maxLength)
    }

    /// The last assistant text of the thread's first request, else that request's outcome detail, else empty.
    public static func summaryText(of thread: AgentThread) -> String {
        guard let first = thread.requests.first else { return "" }
        let end = thread.requests.count > 1 ? thread.requests[1].firstMessageIndex : thread.messages.count
        let upper = max(min(end, thread.messages.count), 0)
        let lower = min(max(first.firstMessageIndex, 0), upper)
        let lastText = thread.messages[lower..<upper].reversed()
            .filter { $0.role == .assistant }
            .compactMap { message -> String? in
                let text = message.content.compactMap { block -> String? in
                    if case .text(let value) = block { value } else { nil }
                }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }.first
        return String((lastText ?? first.outcomeDetail ?? "").prefix(summaryLimit))
    }

    /// The first user message's own text: what the user typed, without the "files changed" note before it or the file
    /// list after it. Nil when the thread has no user text.
    public static func firstPrompt(in thread: AgentThread) -> String? {
        guard let message = thread.messages.first(where: { $0.role == .user }) else { return nil }
        let text = message.content.compactMap { block -> String? in
            if case .text(let value) = block { value } else { nil }
        }.joined(separator: "\n\n")
        let paragraphs = text.components(separatedBy: "\n\n").filter {
            !$0.hasPrefix("Files changed by the user since your last turn:")
                && !$0.hasPrefix("The project currently contains these files:")
                && !$0.hasPrefix("Attached (in order):")
        }
        let prompt = paragraphs.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return prompt.isEmpty ? nil : prompt
    }

    private static func cut(_ text: String, to limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = text.prefix(limit)
        let nextIndex = text.index(text.startIndex, offsetBy: limit)
        if text[nextIndex].isWhitespace { return String(head).trimmingCharacters(in: .whitespaces) }
        if let space = head.lastIndex(where: \.isWhitespace) {
            let candidate = head[..<space].trimmingCharacters(in: .whitespaces)
            if !candidate.isEmpty { return candidate }
        }
        return String(head)
    }
}
