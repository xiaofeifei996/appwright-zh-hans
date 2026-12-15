import ActivityKit
import AgentActivityModel
import Foundation

/// Owns one agent Live Activity. Never throws to callers: a refusal is reported as a string.
@MainActor
final class LiveActivityController {
    static let minUpdateInterval: TimeInterval = 1
    static let dismissAfter: TimeInterval = 15 * 60

    private var activity: Activity<AgentActivityAttributes>?
    private var lastUpdate = Date.distantPast
    private var latest: AgentActivityState?
    private var flushTask: Task<Void, Never>?

    /// Called after an update was handed to ActivityKit and returned.
    private let onDelivered: (AgentActivityState) -> Void

    init(onDelivered: @escaping (AgentActivityState) -> Void = { _ in }) { self.onDelivered = onDelivered }

    var areActivitiesEnabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    /// Needs the app in the foreground. Returns nil on success, otherwise why not.
    func start(_ attributes: AgentActivityAttributes, state: AgentActivityState) -> String? {
        guard areActivitiesEnabled else { return "Live Activities are disabled" }
        do {
            activity = try Activity.request(attributes: attributes, content: .init(state: state, staleDate: nil), pushType: nil)
            lastUpdate = Date()
            return nil
        } catch { return "\(error)" }
    }

    /// The activity of the request in flight. A caller that delivers later takes it now, so a new request's activity
    /// can't receive (or be ended by) what belonged to the one before.
    var current: Activity<AgentActivityAttributes>? { activity }

    /// Hands over the activity and forgets it, dropping anything still waiting to be coalesced.
    func detach() -> Activity<AgentActivityAttributes>? {
        flushTask?.cancel(); flushTask = nil; latest = nil
        defer { activity = nil }
        return activity
    }

    static func deliver(_ state: AgentActivityState, to activity: Activity<AgentActivityAttributes>?) async {
        await activity?.update(.init(state: state, staleDate: nil))
    }

    static func finish(_ final: AgentActivityState, _ activity: Activity<AgentActivityAttributes>?) async {
        await activity?.end(.init(state: final, staleDate: nil),
                            dismissalPolicy: .after(Date().addingTimeInterval(dismissAfter)))
    }

    /// Coalesced to one update per `minUpdateInterval`; the latest state wins.
    func update(_ state: AgentActivityState) {
        latest = state
        guard flushTask == nil else { return }
        let wait = max(0, Self.minUpdateInterval - Date().timeIntervalSince(lastUpdate))
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            await self?.flush()
        }
    }

    private func flush() async {
        flushTask = nil
        guard let state = latest, let activity else { return }
        latest = nil
        lastUpdate = Date()
        await activity.update(.init(state: state, staleDate: nil))
        onDelivered(state)
    }

    /// Delivers `state` now, dropping any pending coalesced update (pause, done: moments that must not wait).
    func updateNow(_ state: AgentActivityState) async {
        flushTask?.cancel(); flushTask = nil
        latest = state
        await flush()
    }

    func end(_ final: AgentActivityState) async {
        await Self.finish(final, detach())
    }

    private static var didEndOrphans = false

    /// Ends the orphans once per process. A second window's launch must not end a running request's activity.
    static func endOrphansOnce() async {
        guard !didEndOrphans else { return }
        didEndOrphans = true
        await endOrphans()
    }

    /// Ends activities left behind by a dead process. Call at launch.
    static func endOrphans() async {
        for orphan in Activity<AgentActivityAttributes>.activities { await orphan.end(nil, dismissalPolicy: .immediate) }
    }
}
