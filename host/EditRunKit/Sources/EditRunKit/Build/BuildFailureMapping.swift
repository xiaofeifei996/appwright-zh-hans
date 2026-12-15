import Foundation

/// Which packaging failures the agent can fix itself, and how they read.
public enum BuildFailureMapping {
    /// Diagnostics for a failure caused by the project's own files (a string catalog the compiler rejects, or compiled
    /// output that collides with a hand-written file), so the build reports `compileFailed` and the agent's fix loop
    /// handles it. Nil for anything else: those stay packaging failures the agent can't act on.
    public static func diagnostics(for error: Error) -> [Diagnostic]? {
        guard let failure = error as? GuestBundleAssembler.Failure else { return nil }
        switch failure {
        case .catalog(.malformed(let file, let reason)): return [diagnostic(file: file, message: reason)]
        case .catalog(.overBudget(let file, let reason)): return [diagnostic(file: file, message: "\(file) \(reason). Make it smaller.")]
        case .catalog(.unsupported(let key, let file)):
            return [diagnostic(file: file, message: "\"\(key)\" uses a device variation, which isn't supported. Use a plain string or a plural variation instead.")]
        case .compiledOutputClash(let catalog, let output, let existing):
            let hand = existing == output ? "the hand-written file \(existing)" : "the hand-written file \(existing) (same path, different case)"
            return [diagnostic(file: catalog, message: "\(catalog) compiles to \(output), which clashes with \(hand). Delete one of them.")]
        case .assetClashesWithBundle, .invalidAssetPath, .invalidResourcePath, .unreadableResource, .duplicateResourceBundle,
             .packageResources, .resourceClash: return nil
        }
    }

    private static func diagnostic(file: String, message: String) -> Diagnostic {
        Diagnostic(file: "Assets/\(file)", line: 0, column: 0, severity: .error, message: message)
    }
}
