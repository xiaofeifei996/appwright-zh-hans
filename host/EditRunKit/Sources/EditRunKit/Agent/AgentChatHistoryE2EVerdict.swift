import Foundation

/// Pass/fail for `-agent-chat-history-e2e`: chat A makes two requests, New Chat, chat B makes one, the app is killed
/// and relaunched, A is reopened and makes a third request, then Undo. Checks what a user would notice: both chats are
/// listed with titles, A's third request continued A's conversation (and nothing of B's), A's undo restores A's files,
/// and B's saved chat is whole.
public enum AgentChatHistoryE2EVerdict {
    public typealias FileState = AgentChatE2EVerdict.FileState

    public struct Chat: Equatable, Sendable {
        public var id: UUID
        public var title: String?
        public var titleSource: TitleSource?
        public var requestCount: Int
        public var isCurrent: Bool
        public init(id: UUID, title: String?, titleSource: TitleSource?, requestCount: Int, isCurrent: Bool) {
            self.id = id; self.title = title; self.titleSource = titleSource
            self.requestCount = requestCount; self.isCurrent = isCurrent
        }
    }

    /// What chat B's archive folder holds after it was archived by the reopen.
    public struct ArchivedChat: Equatable, Sendable {
        public var requestCount: Int
        public var messageCount: Int
        public var snapshotCount: Int
        public init(requestCount: Int, messageCount: Int, snapshotCount: Int) {
            self.requestCount = requestCount; self.messageCount = messageCount; self.snapshotCount = snapshotCount
        }
    }

    public struct Observation: Sendable {
        public var chatAID: UUID, chatBID: UUID
        public var promptA: String, promptB: String
        /// `session.chats` once A is current again.
        public var chats: [Chat]
        public var requestOutcomesA: [String], requestOutcomesB: [String]
        public var activeChatID: UUID?
        public var activeRequestCount: Int
        public var filesAfterA2: FileState, filesAfterB: FileState, filesBeforeA3: FileState
        public var filesAfterA3: FileState, filesAfterUndo: FileState
        /// A's thread as saved when its second request finished, before B existed.
        public var threadAfterA2: AgentThread
        /// The active (A's) thread after request 3, read back from disk.
        public var activeThreadAfterA3: AgentThread?
        /// What the backend received on request 3's first turn, and its system prompt.
        public var thirdRequestFirstSend: [AgentMessage]?
        public var thirdRequestSystem: String?
        public var archivedB: ArchivedChat?
        public var expectedBMessageCount: Int
        public var sessionLastError: String?

        public init(chatAID: UUID, chatBID: UUID, promptA: String, promptB: String, chats: [Chat],
                    requestOutcomesA: [String], requestOutcomesB: [String], activeChatID: UUID?, activeRequestCount: Int,
                    filesAfterA2: FileState, filesAfterB: FileState, filesBeforeA3: FileState, filesAfterA3: FileState,
                    filesAfterUndo: FileState, threadAfterA2: AgentThread, activeThreadAfterA3: AgentThread?,
                    thirdRequestFirstSend: [AgentMessage]?, thirdRequestSystem: String?, archivedB: ArchivedChat?,
                    expectedBMessageCount: Int, sessionLastError: String?) {
            self.chatAID = chatAID; self.chatBID = chatBID; self.promptA = promptA; self.promptB = promptB
            self.chats = chats; self.requestOutcomesA = requestOutcomesA; self.requestOutcomesB = requestOutcomesB
            self.activeChatID = activeChatID; self.activeRequestCount = activeRequestCount
            self.filesAfterA2 = filesAfterA2; self.filesAfterB = filesAfterB; self.filesBeforeA3 = filesBeforeA3
            self.filesAfterA3 = filesAfterA3; self.filesAfterUndo = filesAfterUndo
            self.threadAfterA2 = threadAfterA2; self.activeThreadAfterA3 = activeThreadAfterA3
            self.thirdRequestFirstSend = thirdRequestFirstSend; self.thirdRequestSystem = thirdRequestSystem
            self.archivedB = archivedB; self.expectedBMessageCount = expectedBMessageCount
            self.sessionLastError = sessionLastError
        }
    }

    public static let contentView = "ContentView.swift"

    public static func evaluate(_ o: Observation) -> (pass: Bool, reasons: [String]) {
        var reasons: [String] = []
        reasons += requestDifferences(o)
        reasons += listDifferences(o)
        reasons += fileDifferences(o)
        reasons += conversationDifferences(o)
        if let error = o.sessionLastError { reasons.append("the session reported an error: \(error)") }
        return (reasons.isEmpty, reasons)
    }

    private static func requestDifferences(_ o: Observation) -> [String] {
        var reasons: [String] = []
        for (name, outcomes, expected) in [("A", o.requestOutcomesA, 3), ("B", o.requestOutcomesB, 1)] {
            if outcomes.count != expected { reasons.append("chat \(name) ran \(outcomes.count) requests, expected \(expected)") }
            for outcome in outcomes where outcome != "succeeded" { reasons.append("a request in chat \(name) had outcome \(outcome), expected succeeded") }
        }
        if o.activeChatID != o.chatAID { reasons.append("the active chat is not A after the reopen") }
        if o.activeRequestCount != 3 { reasons.append("A's thread has \(o.activeRequestCount) requests, expected 3") }
        return reasons
    }

    private static func listDifferences(_ o: Observation) -> [String] {
        guard o.chats.count == 2 else { return ["the list shows \(o.chats.count) chats, expected 2 (A and B)"] }
        var reasons: [String] = []
        let current = o.chats.filter(\.isCurrent)
        if current.map(\.id) != [o.chatAID] { reasons.append("the current chat in the list is not A") }
        if o.chats.first?.isCurrent != true { reasons.append("the current chat is not listed first") }
        for (chat, prompt, name, count) in [(o.chats.first { $0.id == o.chatAID }, o.promptA, "A", 3),
                                            (o.chats.first { $0.id == o.chatBID }, o.promptB, "B", 1)] {
            guard let chat else { reasons.append("chat \(name) is missing from the list"); continue }
            if chat.requestCount != count { reasons.append("chat \(name) lists \(chat.requestCount) requests, expected \(count)") }
            guard let title = chat.title, !title.isEmpty else { reasons.append("chat \(name) has no title"); continue }
            if chat.titleSource == .prompt, title != ChatTitle.fallback(prompt: prompt) {
                reasons.append("chat \(name)'s title \"\(title)\" isn't the first prompt's opening line")
            }
            if title.count > ChatTitle.maxLength { reasons.append("chat \(name)'s title is longer than \(ChatTitle.maxLength) characters") }
        }
        return reasons
    }

    private static func fileDifferences(_ o: Observation) -> [String] {
        var reasons: [String] = []
        if o.filesBeforeA3 != o.filesAfterB { reasons.append("reopening A changed the project's files") }
        if o.filesAfterA3.hashes[contentView] == o.filesAfterA2.hashes[contentView] {
            reasons.append("request 3 didn't change \(contentView)")
        }
        if o.filesAfterUndo != o.filesBeforeA3 { reasons.append("undo didn't restore the files from before request 3") }
        if o.filesAfterUndo.hashes[contentView] != o.filesAfterA2.hashes[contentView] {
            reasons.append("undo didn't restore A's \(contentView) from request 2")
        }
        return reasons
    }

    private static func conversationDifferences(_ o: Observation) -> [String] {
        var reasons: [String] = []
        let history = o.threadAfterA2.messages
        if let first = o.thirdRequestFirstSend {
            if !APIHistory.continues(history, in: first) || first.count != history.count + 1 {
                reasons.append("request 3 didn't start from A's history plus one new message")
            }
            if first.contains(where: { text(of: $0).contains(o.promptB) }) { reasons.append("chat B's messages leaked into A's request") }
            let changed = o.filesAfterB.hashes.filter { o.filesAfterA2.hashes[$0.key] != $0.value }.keys.sorted()
            let note = first.last.map(text) ?? ""
            for name in changed where !note.contains(name) { reasons.append("request 3's message doesn't tell the agent \(name) changed") }
        } else {
            reasons.append("the backend never received request 3")
        }
        let prefix = o.threadAfterA2.prefix
        if prefix == nil || o.activeThreadAfterA3?.prefix != prefix { reasons.append("A's prefix changed across the reopen") }
        if o.thirdRequestSystem != prefix?.system { reasons.append("request 3 didn't send A's prefix system prompt") }
        if let b = o.archivedB {
            if b.requestCount != 1 || b.messageCount != o.expectedBMessageCount || b.snapshotCount < 1 {
                reasons.append("chat B's archived folder is damaged: \(b)")
            }
        } else {
            reasons.append("chat B's archived folder can't be read")
        }
        return reasons
    }

    private static func text(of message: AgentMessage) -> String {
        message.content.compactMap { if case .text(let value) = $0 { value } else { nil } }.joined(separator: "\n")
    }
}
