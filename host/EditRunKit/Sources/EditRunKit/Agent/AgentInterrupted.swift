import Foundation

/// A request that was cut short (the app was killed, crashed or lost power mid-run) and left nothing but its messages.
/// The chat shows it with what it had done so far and offers Continue.
public struct AgentInterruptedRequest: Equatable, Sendable {
    let open: AgentOpenRequest
    /// The tool calls the saved messages show, in order: the transcript so far.
    public let log: [AgentLogEntry]

    public var index: Int { open.index }
    /// What the user typed.
    public var prompt: String { open.prompt }
    public var startedAt: Date { open.startedAt }
}

extension AgentThread {
    /// The request a freshly loaded thread was cut short in, if any. A thread saved with `openRequest` says so itself.
    /// An older thread's first request is recognised by what it left: messages, no request summary and no pending
    /// record (an unfinished later request can't be told from an Undo note, so older threads only get the first).
    func openRequestToResume(fallbackStart: Date) -> AgentOpenRequest? {
        guard pendingRequest == nil else { return nil }
        if let open = openRequest { return requests.count <= open.index ? open : nil }
        guard requests.isEmpty, !messages.isEmpty, let prompt = ChatTitle.firstPrompt(in: self) else { return nil }
        return AgentOpenRequest(index: 0, prompt: prompt, firstMessageIndex: 0, startedAt: fallbackStart)
    }

    /// The tool calls from `firstMessageIndex` on, as the log rows a finished request would show.
    func transcriptLog(from firstMessageIndex: Int) -> [AgentLogEntry] {
        var log: [AgentLogEntry] = []
        for message in messages.dropFirst(firstMessageIndex) where message.role == .assistant {
            for case .toolUse(_, let name, let input, _) in message.content {
                let target = ["name", "topic", "path", "attachment"].lazy.compactMap { input?[$0]?.stringValue }.first
                log.append(AgentLogEntry(id: log.count, kind: .toolCall(name: name, target: target)))
            }
        }
        return log
    }

    /// The thread as a new message finds it once `open` is given up on. A request that never got a reply is taken
    /// back out, so the user's new message replaces it rather than repeating it: only the block `send` added goes,
    /// because it may have joined a user message that already held tool results or an undo note. That block is the text
    /// and the attachments before it. One that did get further stays in the
    /// thread as a request that didn't finish.
    func abandoning(_ open: AgentOpenRequest) -> AgentThread {
        var copy = self
        copy.openRequest = nil
        let repliedTo = messages.count > open.firstMessageIndex + 1
        guard repliedTo else {
            copy.messages = messages.prefix(open.firstMessageIndex).map { $0 }
            if let joined = messages[safe: open.firstMessageIndex] {
                // `send` added the attachments and then the text; take back all of them.
                var kept = Array(joined.content.dropLast())
                while case .attachment? = kept.last { kept.removeLast() }
                if !kept.isEmpty { copy.messages.append(AgentMessage(role: joined.role, content: kept)) }
            }
            return copy
        }
        copy.requests.append(AgentRequestSummary(
            index: open.index, prompt: open.prompt, firstMessageIndex: open.firstMessageIndex, outcome: "interrupted",
            outcomeDetail: nil, usage: TokenUsage(),
            costUSD: open.knownCostUSD.flatMap { open.hasUnpricedTurn == true ? nil : $0 }, filesChanged: [],
            log: transcriptLog(from: open.firstMessageIndex), startedAt: open.startedAt, wallTimeSeconds: 0,
            replacedReviewCostUSD: open.replacedReviewCostUSD, replacedReviewCostUnknown: open.replacedReviewCostUnknown))
        return copy
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
