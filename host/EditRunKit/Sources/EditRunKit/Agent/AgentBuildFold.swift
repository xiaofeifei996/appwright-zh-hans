import Foundation

/// The rule that folds a failed build once the agent has fixed it.
public enum AgentBuildFold {
    /// IDs of the failed builds in `log` that a later successful build followed. Pass one request's log: a pass in
    /// the next request never folds an earlier request's failure.
    public static func resolvedFailures(in log: [AgentLogEntry]) -> Set<Int> {
        guard let lastPass = log.lastIndex(where: { if case .build(true, _, _) = $0.kind { true } else { false } }) else {
            return []
        }
        return Set(log[..<lastPass].compactMap { entry in
            if case .build(false, _, _) = entry.kind { entry.id } else { nil }
        })
    }
}
