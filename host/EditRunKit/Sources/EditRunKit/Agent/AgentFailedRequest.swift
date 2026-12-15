import Foundation

/// A request that ended on an API error with its conversation intact (it ends with a user message), kept with the
/// thread so Retry can resume it, in this session or after a relaunch. The messages are the thread's own; this holds
/// what they don't: the counters, so the retried request goes on accumulating them.
public struct AgentFailedRequest: Codable, Equatable, Sendable {
    public var index: Int
    public var prompt: String
    public var firstMessageIndex: Int
    public var startedAt: Date
    /// The runner's counters as of the failure, with the failed call itself taken back out of the turn count.
    public var progress: AgentRunner.Progress
    public var snapshotID: Int?

    public init(index: Int, prompt: String, firstMessageIndex: Int, startedAt: Date, progress: AgentRunner.Progress,
                snapshotID: Int? = nil) {
        self.snapshotID = snapshotID
        self.index = index; self.prompt = prompt; self.firstMessageIndex = firstMessageIndex
        self.startedAt = startedAt; self.progress = progress
    }

    /// Whether a request that ended with `label` and `log` is one Retry offers: an API error, or a stop iOS forced when it
    /// ended the request's background task. A cancel the user chose is not.
    static func isRetryableEnd(label: String, log: [AgentLogEntry]) -> Bool {
        label == "api_error" || (label == "cancelled" && log.contains { $0.kind == .stoppedInBackground })
    }

    /// What `runner` left behind, or nil when the request can't be resumed: it didn't end on an API error or a background
    /// stop, or the conversation doesn't end with a user message the next call could answer (a refused or malformed reply).
    @MainActor init?(of runner: AgentRunner, messages: [AgentMessage], index: Int, prompt: String, firstMessageIndex: Int, startedAt: Date,
                          snapshotID: Int? = nil) {
        guard Self.isRetryableEnd(label: runner.outcomeDescription.label, log: runner.log), messages.last?.role == .user else { return nil }
        var progress = runner.progress
        // A turn counted when its call started and never accounted for is the call that failed: retrying makes it again.
        let accounted = progress.log.contains { entry in
            if case .turnUsage(let turn, _, _) = entry.kind { turn == progress.turns } else { false }
        }
        if !accounted { progress.turns = max(0, progress.turns - 1) }
        self.init(index: index, prompt: prompt, firstMessageIndex: firstMessageIndex, startedAt: startedAt, progress: progress, snapshotID: snapshotID)
    }
}

extension AgentThread {
    /// Whether `failed` can still be resumed from this thread: it is the latest request, ended on an API error or a background stop, and the
    /// conversation still ends where it did (with a user message), with nothing in flight.
    func isResumable(_ failed: AgentFailedRequest) -> Bool {
        guard let last = requests.last, last.index == failed.index,
              AgentFailedRequest.isRetryableEnd(label: last.outcome, log: last.log),
              pendingRequest == nil, openRequest == nil, messages.last?.role == .user,
              failed.firstMessageIndex < messages.count else { return false }
        return true
    }
}
