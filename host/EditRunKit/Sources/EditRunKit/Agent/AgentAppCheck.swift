import Foundation

/// How a watch of the running guest ended.
public enum GuestWatchEnd: Equatable, Sendable {
    /// The window passed with the guest still up.
    case windowElapsed
    /// The guest ended during the window; the launch record says how.
    case exited
    /// The user tapped Back: the cover went away while the guest kept running.
    case hidden
}

/// Pure decisions for the agent's app check, shared by the host handler and tests.
public enum AgentAppCheck {
    /// Maps a launch record and how the watch ended to the outcome the agent is told.
    /// `stopRequestedByCheck` is set when the check itself stopped the guest after the window.
    public static func classify(launch: GuestLaunchRecord, end: GuestWatchEnd,
                                stopRequestedByCheck: Bool) -> AgentAppRunOutcome {
        switch launch.outcome {
        case .certificateMissing, .signatureRejected, .extensionMissing: return .unavailable
        case .signFailed, .launchFailed: return .launchFailed
        case .crashed: return .crashed
        case .stopped, .replaced:
            return stopRequestedByCheck && end == .windowElapsed ? .running : .stoppedByUser
        case .launched: return end == .hidden ? .stoppedByUser : .running
        }
    }

    /// Whether a healthy check keeps the app open: only the final check does, and only when the user's launch
    /// setting is on. Otherwise the check stops the guest and closes the cover.
    public static func shouldLeaveOpen(isFinal: Bool, outcome: AgentAppRunOutcome, launchesAfterBuild: Bool) -> Bool {
        isFinal && outcome == .running && launchesAfterBuild
    }
}
