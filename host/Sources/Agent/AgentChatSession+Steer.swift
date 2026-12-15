import EditRunKit
import Foundation

/// Steering a running request: messages typed while the agent works wait in the runner until its next tool-result
/// boundary (see `AgentRunner.enqueue`). What a request ends without delivering is sent on as the next request when
/// it finished, and handed back to the composer when it didn't (`AgentSteerFollowUp`).
extension AgentChatSession {
    /// Messages waiting for the next step of the request in flight, oldest first.
    var queuedSteer: [QueuedNote] { isRunning ? activeRunner?.queued ?? [] : [] }

    /// The composer takes added messages while a request runs, but not during a review, and not while the agent waits
    /// for answers (answering is a separate channel).
    var canSteer: Bool { isRunning && !isReviewing && pendingAsk == nil && unusableReason == nil }

    /// Queues `text` for the running request. False when it wasn't taken (nothing running, a question waiting, a
    /// blank message): the caller keeps the text.
    @discardableResult
    func steer(_ text: String) -> Bool {
        guard canSteer, let runner = activeRunner else { return false }
        return runner.enqueue(text) != nil
    }

    /// Takes a queued message back, before it is delivered.
    func withdrawSteer(_ id: UUID) { activeRunner?.withdraw(id) }

    /// The text a cancelled or failed request handed back, once; nil when there is none.
    func takeReturnedDraft() -> String? {
        defer { returnedDraft = nil }
        return returnedDraft
    }

    /// Empties the finished request's queue and decides what becomes of it. Call before `finish()` and before anything
    /// that could start the next request, which replaces the runner.
    func takeUndeliveredSteer() -> AgentSteerFollowUp {
        guard let runner = activeRunner else { return .none }
        return AgentSteerFollowUp.after(runner.outcome, leaving: runner.takeQueued())
    }

    /// A request that ended without a summary (it failed before or during the run): its queued text goes back.
    func finishReturningSteer() {
        let steer = takeUndeliveredSteer()
        finish()
        apply(steer)
    }

    func apply(_ followUp: AgentSteerFollowUp) {
        switch followUp {
        case .none: break
        case .returnToComposer(let text): returnedDraft = [returnedDraft, text].compactMap { $0 }.joined(separator: "\n\n")
        case .send(let text):
            // A send that was refused (no key, damaged thread, or the user started a request meanwhile, say while the
            // app launched) keeps the user's words.
            if !send(text) { apply(.returnToComposer(text)) }
        }
    }
}

extension AgentChatSession {
    /// Screenshot scenes (`-ui-demo agent-chat-steer-*`): adds `texts` to the running request once its runner has
    /// started turn `turn`, so a message lands while the agent is in that turn.
    func steerWhenRunning(_ texts: [String], fromTurn turn: Int) async {
        let poll = Duration.milliseconds(20)
        for _ in 0..<500 {
            if let runner = activeRunner, runner.turns >= turn { break }
            try? await Task.sleep(for: poll)
        }
        texts.forEach { steer($0) }
    }
}
