import Foundation
import os

/// Keeps a request inside the model's context window. Each turn's prompt plus its output (which the next prompt
/// carries) is measured against the window: past `trimPercent` the guard fires once, and every later turn of the
/// request sends the history trimmed at that point (`ContextGuardTrimmer`); still past `fullPercent` after that, the
/// request ends with `.contextFull`. The stored thread is never trimmed.
extension AgentRunner {
    static let trimPercent = 80
    static let fullPercent = 95
    nonisolated static let contextFullMessage = "This chat is too long to continue. Start a new chat to keep working on this project."
    private static let guardLog = Logger(subsystem: "studio.blackpaw.appwright", category: "context-guard")

    enum GuardDecision: Equatable { case none, trim, full }

    /// What the guard makes of a turn's measurement. Pure: `applyGuard` acts on it.
    func guardDecision(for turn: AgentTurn) -> GuardDecision {
        let window = model.contextWindow
        let measured = turn.usage.context + turn.usage.output
        if guardBoundary != nil { return measured * 100 >= window * Self.fullPercent ? .full : .none }
        return measured * 100 >= window * Self.trimPercent ? .trim : .none
    }

    /// Called after each turn is accounted for and before it joins the thread. Trimming fixes the boundary at the
    /// turn about to join; a full window ends the request with `.contextFull`, but only when the turn would send
    /// another request (a closing turn finishes as usual).
    func applyGuard(after turn: AgentTurn) -> Outcome? {
        switch guardDecision(for: turn) {
        case .none: return nil
        case .trim: guardBoundary = messages.count; return nil
        case .full: return turn.stopReason.continuesRequest ? .contextFull : nil
        }
    }

    /// The guard's boundary isn't saved with a paused request, so a resumed one sends its history untrimmed and any
    /// thinking signed against the trimmed copy goes through the API's drop path. Accepted (1M windows rarely get
    /// here); logged so it can be spotted.
    func noteGuardLostOnResume(_ progress: Progress) {
        let window = model.contextWindow
        guard let usage = progress.log.last(where: { if case .turnUsage = $0.kind { true } else { false } }),
              case .turnUsage(_, let last, _) = usage.kind,
              (last.context + last.output) * 100 >= window * Self.trimPercent else { return }
        Self.guardLog.notice("Resumed a request past \(Self.trimPercent)% of the context window; its trim was not kept.")
    }
}

extension StopReason {
    /// The turns whose tool calls the runner answers with another request (`AgentRunner.step`'s `runTools` branch).
    var continuesRequest: Bool { self == .toolUse || self == .maxTokens }
}
