import Foundation

/// What one frontend call produced.
public struct PackageCompileOutput: Equatable, Sendable {
    public let exitCode: Int32
    /// The compiler's diagnostics text for this call alone.
    public let log: String
    public init(exitCode: Int32, log: String) { self.exitCode = exitCode; self.log = log }
}

/// "Compiling <package> (i of n)": counts only the steps that actually compile.
public struct PackageBuildProgress: Equatable, Sendable {
    public let package: String
    public let module: String
    public let index: Int
    public let total: Int
}

public enum PackageBuildResult: Equatable, Sendable {
    /// Module names that were built this run, and ones whose cached products were reused.
    case built(compiled: [String], reused: [String])
    case failed(step: PackageBuildStep, exitCode: Int32, log: String)
    case setupFailed(String)
}

/// Runs a plan: a step whose `.complete` marker exists is reused, every other one is built into its own directory
/// and marked last, so a failure or an interruption never leaves something that looks finished.
public struct PackageBuildRunner: Sendable {
    public typealias Compile = @Sendable (_ step: PackageBuildStep, _ arguments: [String]) -> PackageCompileOutput

    private let env: BuildEnvironment
    private let compile: Compile

    public init(env: BuildEnvironment, compile: @escaping Compile) { self.env = env; self.compile = compile }

    public func run(_ plan: PackageBuildPlan, progress: (PackageBuildProgress) -> Void) -> PackageBuildResult {
        let fm = FileManager.default
        let pending = plan.steps.filter { !fm.fileExists(atPath: $0.marker.path) }
        let compiling = pending.filter { $0.kind == .swift }
        var compiled: [String] = []
        for step in pending {
            if step.kind == .swift, let at = compiling.firstIndex(of: step) {
                progress(PackageBuildProgress(package: step.package, module: step.module, index: at + 1, total: compiling.count))
            }
            do {
                try? fm.removeItem(at: step.directory)
                try fm.createDirectory(at: step.directory, withIntermediateDirectories: true)
                switch step.kind {
                case .headerOnlyC: try writeShim(step)
                case .swift:
                    if let bundle = step.resourceBundle {
                        try bundle.accessorSource.write(to: step.directory.appendingPathComponent(ResourceAccessor.fileName), atomically: true, encoding: .utf8)
                    }
                    let output = compile(step, try step.arguments(env: env))
                    guard output.exitCode == 0 else { return failed(step, output) }
                    guard fm.fileExists(atPath: step.moduleFile.path), fm.fileExists(atPath: step.objectFile.path) else {
                        return failed(step, PackageCompileOutput(exitCode: 0, log: "The compiler didn't produce \(step.module)'s module and object."))
                    }
                }
                try Data().write(to: step.marker)
            } catch {
                try? fm.removeItem(at: step.directory)
                return .setupFailed("\(step.package): \(error.localizedDescription)")
            }
            compiled.append(step.module)
        }
        return .built(compiled: compiled, reused: plan.steps.map(\.module).filter { !compiled.contains($0) })
    }

    private func failed(_ step: PackageBuildStep, _ output: PackageCompileOutput) -> PackageBuildResult {
        try? FileManager.default.removeItem(at: step.marker)
        return .failed(step: step, exitCode: output.exitCode, log: output.log)
    }

    /// Header-only C: the headers beside a generated module map. No C compiler runs; the static inlines are compiled
    /// into the object of whichever Swift module calls them.
    private func writeShim(_ step: PackageBuildStep) throws {
        guard let include = step.includeDirectory else { return }
        for header in step.headers {
            let destination = step.directory.appendingPathComponent(header)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: include.appendingPathComponent(header), to: destination)
        }
        let map = "module \(step.module) {\n" + step.headers.map { "  header \"\($0)\"\n" }.joined() + "  export *\n}\n"
        try map.write(to: step.moduleMap, atomically: true, encoding: .utf8)
    }
}
