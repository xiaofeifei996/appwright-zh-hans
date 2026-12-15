import Foundation

/// What a package's failed compile looks like to the user and the agent: the package is named, its files are shown
/// as `<package>/<path>`, and the message says the code isn't theirs.
public enum PackageDiagnostics {
    public static func message(for step: PackageBuildStep) -> String { "\(step.package) failed to compile (not your code)." }

    public static func diagnostics(log: String, step: PackageBuildStep, exitCode: Int32 = 1) -> [Diagnostic] {
        let parsed = DiagnosticsParser.parse(log: log, snapshotDir: step.packageRoot.path).map { d in
            Diagnostic(file: d.file.map { "\(step.package)/\($0)" }, line: d.line, column: d.column, severity: d.severity,
                       message: d.message, notes: d.notes)
        }
        guard !parsed.contains(where: { $0.severity == .error }) else { return parsed }
        return parsed + [Diagnostic(file: nil, line: 0, column: 0, severity: .error,
                                    message: "The compiler exited with code \(exitCode) while building \(step.package).")]
    }
}
