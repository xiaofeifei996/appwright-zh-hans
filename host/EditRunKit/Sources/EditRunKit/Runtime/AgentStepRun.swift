import Foundation

/// A driven sequence as the run report sees it. The host appends one `shot` of its own after the agent's steps to
/// capture the final screen; this splits that capture off from the agent's steps.
public struct AgentStepRun: Equatable, Sendable {
    /// One result per step the agent asked for, in order.
    public let steps: [AgentStepResult]
    /// The element list after the steps, from the host's trailing capture; nil when that capture didn't answer.
    public let finalTree: String?

    public init(_ run: GuestStepDriver.Run, agentStepCount: Int) {
        steps = Array(run.results.prefix(agentStepCount))
        let trailing = run.results.count > agentStepCount ? run.results[agentStepCount] : nil
        finalTree = trailing.flatMap { $0.status == .ok ? $0.tree : nil }
    }

    /// How the check ended once the steps are taken into account: an app that died or was stopped during the steps
    /// ended that way, whatever the window said.
    public static func end(watch: GuestWatchEnd, steps: GuestStepDriver.End?) -> GuestWatchEnd {
        switch steps {
        case nil: watch
        case .exited?: .exited
        case .hidden?: .hidden
        }
    }

    /// Which moment a picture from result `index` shows: an agent `shot` step's, or the host's trailing capture.
    public static func shotLabel(index: Int, agentStepCount: Int) -> String {
        index < agentStepCount ? "step \(index + 1)" : "after the steps"
    }
}
