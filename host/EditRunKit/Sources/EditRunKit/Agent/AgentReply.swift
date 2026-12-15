import Foundation

extension AgentMessage {
    /// What an assistant message says when it ends a turn: its text blocks joined, trimmed. Nil for a message that still
    /// has tool calls (it is mid-work, not a reply), one with no text, or a user message.
    var replyText: String? {
        guard role == .assistant else { return nil }
        var parts: [String] = []
        for block in content {
            switch block {
            case .toolUse: return nil
            case .text(let text): parts.append(text)
            default: break
            }
        }
        let joined = parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }
}

extension AgentRunner {
    /// The reply the agent just ended its turn with, if the thread's last message is one.
    static func finalReply(in messages: [AgentMessage]) -> String? { messages.last?.replyText }
}

extension AgentThread {
    /// The agent's reply to a request: the text of the request's final assistant message. It is read from the messages,
    /// so requests saved before replies were shown have one too. Nil when the request ended without a final message of
    /// text (stopped mid-work, cancelled, refused).
    public func reply(for request: AgentRequestSummary) -> String? {
        let start = request.firstMessageIndex
        guard messages.indices.contains(start) else { return nil }
        let next = requests.filter { $0.firstMessageIndex > start }.map(\.firstMessageIndex).min() ?? messages.count
        let end = min(next, messages.count)
        guard let last = messages[start..<end].last(where: { $0.role == .assistant }) else { return nil }
        return last.replyText
    }
}

extension AgentTools {
    /// The tools whose calls can change the project, the same set as the effects `changesProject` names. Used where
    /// only the saved tool calls are left (a request cut short), so a call that may have changed files counts.
    static let projectChangingToolNames: Set<String> = [
        "write_file", editFileName, "delete_file", "write_asset", "download_asset", "set_app_icon", addToAppName, addPackageName,
        removePackageName, renameAppName,
    ]
}

extension AgentThread {
    /// Whether the saved messages from `firstMessageIndex` on contain a call to a project-changing tool.
    func changedProject(from firstMessageIndex: Int) -> Bool {
        messages.dropFirst(firstMessageIndex).contains { message in
            message.role == .assistant && message.content.contains { block in
                if case .toolUse(_, let name, _, _) = block { AgentTools.projectChangingToolNames.contains(name) } else { false }
            }
        }
    }
}

extension ToolOutcome.Effect {
    /// Whether the call changed the project: its files, assets, icon, name or packages. Notes and builds don't count.
    var changesProject: Bool {
        switch self {
        case .wroteFile, .deletedFile, .wroteAsset, .deletedAsset, .setIcon, .addedToApp, .addedPackage, .removedPackage,
             .renamedApp: true
        case .none, .built, .updatedNotes: false
        }
    }
}
