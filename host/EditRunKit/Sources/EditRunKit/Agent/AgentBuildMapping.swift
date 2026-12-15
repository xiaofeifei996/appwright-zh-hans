import Foundation

/// Turns the host's build outcome into what the agent is told. Compile and link problems come back as
/// diagnostics the model can fix; everything the model can't act on (busy, restart, packaging) is "unavailable".
public enum AgentBuildMapping {
    /// The host's build statuses, plus `refused` for a call that was turned away before running.
    public enum Kind: Sendable, CaseIterable {
        case succeeded, compileFailed, linkFailed, packageFailed, dependencyFailed, needsRestart, busy, setupFailed, refused
    }

    public static func result(kind: Kind, diagnostics: [Diagnostic], message: String?) -> AgentBuildResult {
        switch kind {
        case .succeeded:
            return .succeeded
        case .compileFailed:
            return .failed(diagnostics.isEmpty ? [unknownError(message ?? "The build failed.")] : diagnostics)
        case .linkFailed:
            return .failed(diagnostics.isEmpty ? [unknownError(message ?? "Linking failed.")] : diagnostics)
        case .packageFailed:
            return .unavailable(message ?? "Packaging the app failed.")
        case .dependencyFailed:
            return .unavailable(message ?? "A package failed to compile (not your code).")
        case .needsRestart:
            return .unavailable(message ?? "The app must be restarted before it can build again.")
        case .busy:
            return .unavailable(message ?? "Another build is already running.")
        case .setupFailed:
            return .unavailable(message ?? "The build couldn't start.")
        case .refused:
            return .unavailable(message ?? "A build can't start right now.")
        }
    }

    private static func unknownError(_ message: String) -> Diagnostic {
        Diagnostic(file: nil, line: 0, column: 0, severity: .error, message: message)
    }
}
