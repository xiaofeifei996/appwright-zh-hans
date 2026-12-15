import Foundation
import AgentActivityModel

/// Rate-limits Live Activity updates: first goes out at once, bursts collapse to the latest at the interval
/// boundary, terminal phases go out immediately, duplicates are dropped. Clock and scheduler are injected.
@MainActor
public final class ActivityUpdateCoalescer {
    public typealias Cancel = @MainActor () -> Void
    public typealias Scheduler = @MainActor (_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Cancel

    private let interval: TimeInterval
    private let now: () -> Date
    private let schedule: Scheduler
    private let send: (AgentActivityState) -> Void
    private var lastSent: AgentActivityState?
    private var lastSentAt: Date?
    private var pending: AgentActivityState?
    private var cancelTimer: Cancel?

    public init(interval: TimeInterval = 1, now: @escaping () -> Date, schedule: @escaping Scheduler,
                send: @escaping (AgentActivityState) -> Void) {
        self.interval = interval; self.now = now; self.schedule = schedule; self.send = send
    }

    public func submit(_ state: AgentActivityState) {
        if let last = lastSent, Self.isTerminal(last.phase) { return }
        if Self.isTerminal(state.phase) {
            clearPending()
            if state != lastSent { emit(state) }
            return
        }
        if state == lastSent { clearPending(); return }
        guard let last = lastSentAt, now().timeIntervalSince(last) < interval else {
            clearPending(); emit(state); return
        }
        pending = state
        guard cancelTimer == nil else { return }
        cancelTimer = schedule(interval - now().timeIntervalSince(last)) { [weak self] in self?.flush() }
    }

    /// For the moments that must not wait for the interval (a pause the user is about to be told about): sends now,
    /// dropping anything held back, unless it repeats the last state or the request is over.
    public func submitNow(_ state: AgentActivityState) {
        if let last = lastSent, Self.isTerminal(last.phase) { return }
        clearPending()
        if state != lastSent { emit(state) }
    }

    private func flush() {
        cancelTimer = nil
        guard let state = pending else { return }
        pending = nil
        emit(state)
    }

    private func emit(_ state: AgentActivityState) {
        lastSent = state; lastSentAt = now(); send(state)
    }

    private func clearPending() {
        cancelTimer?(); cancelTimer = nil; pending = nil
    }

    static func isTerminal(_ phase: AgentActivityState.Phase) -> Bool {
        switch phase {
        case .done, .failed, .stopped: true
        default: false
        }
    }
}
