import Foundation

/// How the app an eval run built behaved when launched, taken from the run's last `AgentAppRunReport`.
public enum EvalLaunch: String, Codable, Equatable, Sendable {
    case running, crashed, launchFailed, hung, unavailable

    /// A main-thread hang this long or longer, with the app otherwise healthy, counts as hung. No agent-facing
    /// threshold exists (the E2E's 2.5 s is a test fixture's minimum), so the eval picks 2 s: a frozen UI a user notices.
    public static let hangThresholdMs = 2_000

    /// Nil, unavailable and a user stop (Stop in the eval doesn't stop the app) all mean no launch verdict.
    public static func classify(_ report: AgentAppRunReport?, hangThresholdMs: Int) -> EvalLaunch {
        guard let report else { return .unavailable }
        switch report.outcome {
        case .crashed: return .crashed
        case .launchFailed: return .launchFailed
        case .unavailable, .stoppedByUser: return .unavailable
        case .running:
            let longest = report.diagnostics?.longestHang?.ms ?? 0
            return longest >= hangThresholdMs ? .hung : .running
        }
    }

    /// "Launched", "Crashed", "Hung", "Didn't launch", "Not checked".
    public var label: String {
        switch self {
        case .running: "Launched"
        case .crashed: "Crashed"
        case .launchFailed: "Didn't launch"
        case .hung: "Hung"
        case .unavailable: "Not checked"
        }
    }
}
