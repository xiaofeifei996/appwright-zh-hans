import Foundation
import Observation

/// What the guest cover shows while the agent checks the user's app: who is driving, how long is left, and the
/// hand-over once a healthy final check leaves the app open.
public struct AgentCheckPresentation: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        /// The check has started; the app is being installed and launched, so no window is running yet.
        case opening
        /// The watch window is running from `since`.
        case checking(since: Date)
        /// The window is over and the agent is driving the app: step `step` (1-based) of `of`.
        case driving(step: Int, of: Int)
        /// A healthy final check left the app open: the app is the user's now.
        case done
    }

    /// How long "Done" stays up before the normal capsule returns.
    public static let doneHold: Duration = .seconds(2)

    /// Tells one check from the next, so a stale Done hold can't clear a newer check.
    public let id: Int
    public let seconds: Int
    public let isFinal: Bool
    public var phase: Phase

    public init(id: Int, seconds: Int, isFinal: Bool, phase: Phase) {
        self.id = id; self.seconds = seconds; self.isFinal = isFinal; self.phase = phase
    }

    /// Whether touches on the guest are blocked: while the agent is still checking, not once it has handed over.
    public var blocksTouches: Bool { phase != .done }

    /// The countdown ring belongs to the watch window; once the steps start, the subline names the step instead.
    public var showsCountdown: Bool {
        switch phase {
        case .opening, .checking: true
        case .driving, .done: false
        }
    }

    /// The banner's line while the agent drives the app, or nil in any other phase.
    public var drivingText: String? {
        guard case .driving(let step, let total) = phase else { return nil }
        return "Step \(step) of \(total)"
    }

    /// 1 when the window starts (or hasn't yet), 0 when it has run out.
    public func remainingFraction(at date: Date) -> Double {
        guard case .checking(let since) = phase, seconds > 0 else { return phase == .done ? 0 : 1 }
        let elapsed = date.timeIntervalSince(since)
        return min(1, max(0, 1 - elapsed / Double(seconds)))
    }

    /// Whole seconds left, rounded up, as the ring's label shows them.
    public func secondsLeft(at date: Date) -> Int {
        Int((remainingFraction(at: date) * Double(seconds)).rounded(.up))
    }
}

/// A one-line note at the top of the chat after a check that closed the app.
public struct AgentCheckToast: Equatable, Sendable {
    /// How long the toast stays before it goes away by itself.
    public static let hold: Duration = .seconds(3)

    public let id: Int
    public let text: String
    public let isProblem: Bool

    public init(id: Int, text: String, isProblem: Bool) { self.id = id; self.text = text; self.isProblem = isProblem }

    /// The note for a check that closed the app, or nil: a stopped check is logged in the chat instead, an unavailable
    /// one never opened the app, and one that left the app open says Done on the cover.
    static func make(id: Int, for report: AgentAppRunReport) -> AgentCheckToast? {
        guard !report.leftOpen else { return nil }
        switch report.outcome {
        case .running: return AgentCheckToast(id: id, text: "Check finished", isProblem: false)
        case .crashed, .launchFailed: return AgentCheckToast(id: id, text: "Check found a problem", isProblem: true)
        case .stoppedByUser, .unavailable: return nil
        }
    }
}

/// The agent-check state the guest cover and the chat read. `perform` wraps one check: it shows the check before
/// the launch and clears it however the check ends (window, exit, crash, user stop, error, cancellation). Only
/// `perform` ever shows a check, so a user's own Run never gets the banner.
@MainActor @Observable
public final class AgentCheckTracker {
    public private(set) var current: AgentCheckPresentation?
    public private(set) var toast: AgentCheckToast?

    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var lastID = 0
    @ObservationIgnored private var doneHold: Task<Void, Never>?
    @ObservationIgnored private var toastHold: Task<Void, Never>?

    public init(now: @escaping () -> Date = Date.init,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.now = now
        self.sleep = sleep
    }

    /// Shows the check for the length of `body`, then Done (app left open) or nothing (app closed, with a toast).
    public func perform(_ request: AgentAppRunRequest,
                        _ body: () async throws -> AgentAppRunReport) async throws -> AgentAppRunReport {
        doneHold?.cancel()
        doneHold = nil
        lastID += 1
        let id = lastID
        current = AgentCheckPresentation(id: id, seconds: request.seconds, isFinal: request.isFinal, phase: .opening)
        let report: AgentAppRunReport
        do {
            report = try await body()
        } catch {
            clear(id)
            throw error
        }
        finish(id, report)
        return report
    }

    /// The app is up and the watch window starts now.
    public func watchStarted() {
        guard var shown = current, shown.phase == .opening else { return }
        shown.phase = .checking(since: now())
        current = shown
    }

    /// The agent's step `index` (0-based) of `total` is starting. The trailing capture of the final screen is not
    /// one of the agent's steps, so the number stops at `total`.
    public func stepStarted(_ index: Int, of total: Int) {
        guard var shown = current, shown.phase != .done, total > 0 else { return }
        shown.phase = .driving(step: min(index + 1, total), of: total)
        current = shown
    }

    /// The cover went away: a Done hand-over has nothing left to show. A check in progress ends through `perform`.
    public func guestDismissed() { clearDone() }

    /// A launch is starting. A lingering Done must not appear over someone else's launch (Run, Apps); a check in
    /// progress is unaffected, since its own launch comes through here too.
    public func launchStarted() { clearDone() }

    public func dismissToast(_ id: Int) {
        if toast?.id == id { toast = nil }
    }

    /// Waits for pending Done and toast holds to finish (tests).
    public func settle() async {
        await doneHold?.value
        await toastHold?.value
    }

    private func finish(_ id: Int, _ report: AgentAppRunReport) {
        guard current?.id == id else { return }
        if report.leftOpen && report.outcome == .running {
            current?.phase = .done
            let sleep = sleep
            doneHold = Task { [weak self] in
                do { try await sleep(AgentCheckPresentation.doneHold) } catch { return }
                self?.clear(id)
            }
        } else {
            current = nil
            if let next = AgentCheckToast.make(id: id, for: report) { show(next) }
        }
    }

    /// Shows the toast and takes it down after its hold, whether or not a chat is on screen to show it.
    private func show(_ next: AgentCheckToast) {
        toastHold?.cancel()
        toast = next
        let sleep = sleep
        toastHold = Task { [weak self] in
            do { try await sleep(AgentCheckToast.hold) } catch { return }
            self?.dismissToast(next.id)
        }
    }

    private func clear(_ id: Int) {
        if current?.id == id { current = nil }
    }

    private func clearDone() {
        guard current?.phase == .done else { return }
        doneHold?.cancel()
        doneHold = nil
        current = nil
    }
}
