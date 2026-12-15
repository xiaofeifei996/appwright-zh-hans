import Foundation

/// Removes every thinking and redacted_thinking block before `boundary` in the messages sent to the API.
///
/// A thinking block's signature binds it to the prefix the model saw when it wrote it. The history compactors stub
/// earlier requests, which changes that prefix, so an earlier request's thinking can no longer be verified. The API
/// lets a request leave out a leading run of thinking blocks (never one in between), so all of them before the
/// current request go, and the current request's own blocks, written against the compacted prefix, stay byte-equal.
/// Blocks are only removed, never edited. A pure function: the stored thread keeps every block.
enum ThinkingHistoryStripper {
    /// What an assistant message that held only thinking says instead, as a message can't be empty.
    static let placeholder = "(Thinking from an earlier request, left out.)"

    static func strip(_ messages: [AgentMessage], before boundary: Int) -> [AgentMessage] {
        messages.enumerated().map { index, message in
            guard index < boundary, message.role == .assistant, message.content.contains(where: isThinking) else { return message }
            let kept = message.content.filter { !isThinking($0) }
            return AgentMessage(role: .assistant, content: kept.isEmpty ? [.text(placeholder)] : kept)
        }
    }

    static func isThinking(_ block: ContentBlock) -> Bool {
        guard case .opaque(let value) = block else { return false }
        return ["thinking", "redacted_thinking"].contains(value["type"]?.stringValue)
    }
}
