import Foundation

/// Whether the export action can run for a project. `isInstalled` is the same input `RunLinkResolver` uses, so the
/// menu item is disabled exactly when the run link would say "Build this app first."
public enum ExportAvailability: Equatable, Sendable {
    case available
    case needsBuild
    /// The agent may be rewriting the app, so the installed build could change mid-export.
    case agentRunning
    /// The guest app is running and could modify its files mid-export.
    case appRunning

    public static func state(isInstalled: Bool, isAgentRunning: Bool, isAppRunning: Bool = false) -> ExportAvailability {
        guard isInstalled else { return .needsBuild }
        if isAgentRunning { return .agentRunning }
        return isAppRunning ? .appRunning : .available
    }

    /// One line for the menu explaining why export is unavailable; nil when it is available or the build state speaks for itself.
    public var disabledReason: String? {
        switch self {
        case .available, .needsBuild: nil
        case .agentRunning: "Wait for the agent to finish to export."
        case .appRunning: "Stop the app to export."
        }
    }

    public var isEnabled: Bool { self == .available }
}
