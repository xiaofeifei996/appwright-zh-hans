import Foundation

extension AgentRequestSummary {
    /// Names the request wrote or deleted, once each, in the order they first appeared.
    static func changedFiles(in log: [AgentLogEntry]) -> [String] {
        var seen = Set<String>()
        return log.compactMap { entry -> String? in
            switch entry.kind {
            case .fileWritten(let name, _, _, _), .fileDeleted(let name): seen.insert(name).inserted ? name : nil
            default: nil
            }
        }
    }

    /// The summary of a request that was paused on a question and never answered.
    init(cancelling pending: AgentPendingRequest) {
        let progress = pending.progress
        self.init(index: pending.index, prompt: pending.prompt, firstMessageIndex: pending.firstMessageIndex,
                  outcome: "cancelled", outcomeDetail: nil, usage: progress.usage,
                  costUSD: progress.hasUnpricedTurn ? nil : progress.knownCostUSD,
                  filesChanged: Self.changedFiles(in: progress.log), log: progress.log,
                  startedAt: pending.startedAt, wallTimeSeconds: progress.wallTimeSeconds,
                  questions: progress.questionRounds.isEmpty ? nil : progress.questionRounds)
    }
}

/// What a reloaded, unfinished request can pick up from.
public enum AgentResume: Equatable, Sendable {
    /// Show these questions; the answer continues the request.
    case question(AgentQuestionBatch)
    /// Wait for the foreground, then make the run the thread's trailing `run` call asked for. `partialResults`
    /// answer the calls before it in the same turn.
    case run(toolUseID: String, partialResults: [AgentPartialResult])
    /// Wait for the foreground, then make the final check.
    case finalCheck

    /// The pause this resumption continues, as the runner takes it.
    public var pause: AgentPause {
        switch self {
        case .question: .answer
        case .run(let id, let partial): .run(toolUseID: id, partialResults: partial)
        case .finalCheck: .finalCheck
        }
    }
}

extension AgentThread {
    /// Makes a freshly loaded thread safe to continue. A request that stopped to wait for the user is resumable, and
    /// the thread is returned as is with what to resume: a question (the thread ends with a valid `ask_user` call), a
    /// `run` (it ends with that call, and the record holds the results of the calls before it) or the final check (it
    /// ends with the closing assistant text). Anything else left open is closed: every unanswered call gets a result
    /// (the record's real one where it has one, "Not run" otherwise), and a pending record becomes a cancelled request
    /// summary.
    public func resolvingTail() -> (thread: AgentThread, resume: AgentResume?) {
        if let resume = resumption(openIDs: openToolCallIDs) { return (self, resume) }
        return (closingOpenCalls(), nil)
    }

    /// Answers every unanswered call and turns a pending record into a cancelled summary, so the thread is valid
    /// to continue. A thread with neither is returned unchanged.
    public func closingOpenCalls() -> AgentThread {
        let open = openToolCallIDs
        guard !open.isEmpty || pendingRequest != nil else { return self }
        var closed = self
        if !open.isEmpty {
            var kept: [String: AgentPartialResult] = [:]
            if case .run(_, let partial)? = pendingRequest?.waitingFor {
                kept = Dictionary(partial.map { ($0.toolUseID, $0) }, uniquingKeysWith: { first, _ in first })
            }
            let results = open.map { id -> ContentBlock in
                if let result = kept[id] {
                    return .toolResult(toolUseID: id, text: result.text, isError: result.isError, attachment: result.attachment,
                                       screenshots: result.screenshots)
                }
                return .toolResult(toolUseID: id, text: AgentRunner.notRun, isError: true)
            }
            closed.messages.append(AgentMessage(role: .user, content: results))
        }
        if let pending = pendingRequest {
            closed.requests.append(AgentRequestSummary(cancelling: pending))
            closed.pendingRequest = nil
        }
        return closed
    }

    /// The ids of the final assistant message's tool calls, which have no results yet.
    private var openToolCallIDs: [String] {
        guard let last = messages.last, last.role == .assistant else { return [] }
        return last.content.compactMap { block in
            if case .toolUse(let id, _, _, _) = block { id } else { nil }
        }
    }

    private func resumption(openIDs: [String]) -> AgentResume? {
        guard let pending = pendingRequest, pending.firstMessageIndex < messages.count,
              let last = messages.last, last.role == .assistant else { return nil }
        switch pending.waitingFor {
        case .answer: return question(in: last, openIDs: openIDs)
        case .finalCheck: return openIDs.isEmpty ? .finalCheck : nil
        case .run(let callID, let partial):
            let calls = last.content.compactMap { block -> (id: String, name: String)? in
                if case .toolUse(let id, let name, _, _) = block { (id, name) } else { nil }
            }
            guard calls.contains(where: { $0.id == callID && $0.name == "run" }),
                  partial.allSatisfy({ result in result.toolUseID != callID && openIDs.contains(result.toolUseID) })
            else { return nil }
            return .run(toolUseID: callID, partialResults: partial)
        }
    }

    private func question(in last: AgentMessage, openIDs: [String]) -> AgentResume? {
        guard openIDs.count == 1 else { return nil }
        for block in last.content {
            guard case .toolUse(let id, let name, let input, _) = block else { continue }
            switch name {
            case AskUser.name:
                guard case .success(let questions) = AskUser.validate(input) else { return nil }
                return .question(AgentQuestionBatch(toolUseID: id, questions: questions))
            case RequestNetworkAccess.name:
                guard case .success(let request) = RequestNetworkAccess.validate(input) else { return nil }
                return .question(RequestNetworkAccess.batch(toolUseID: id, request: request))
            default: continue
            }
        }
        return nil
    }
}
