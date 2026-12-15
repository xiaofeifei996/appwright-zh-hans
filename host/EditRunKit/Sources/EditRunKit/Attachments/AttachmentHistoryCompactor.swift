import Foundation

/// Replaces the images of earlier requests with one-line stubs in the messages sent to the API, so a long chat doesn't
/// pay for every picture it was ever shown. Only the messages before the current request are touched, which keeps
/// the prompt-cache prefix stable while a request runs. A pure function of its input: the stored thread keeps the
/// references, and compacting twice gives the same messages. Text and other kinds stay as they were.
enum AttachmentHistoryCompactor {
    static func stub(for name: String) -> String {
        "[Image \(name) attached earlier; call view_attachment to see it again.]"
    }

    static func compact(_ messages: [AgentMessage], before requestStart: Int) -> [AgentMessage] {
        guard requestStart > 0 else { return messages }
        return messages.enumerated().map { index, message in
            guard index < requestStart, message.role == .user else { return message }
            return AgentMessage(role: message.role, content: message.content.map(compact))
        }
    }

    private static func compact(_ block: ContentBlock) -> ContentBlock {
        switch block {
        case .attachment(let ref) where ref.kind.isImage:
            .text(stub(for: ref.name))
        case .toolResult(let id, let text, let isError, let ref?, _) where ref.kind.isImage:
            .toolResult(toolUseID: id, text: text + "\n" + stub(for: ref.name), isError: isError)
        default:
            block
        }
    }
}
