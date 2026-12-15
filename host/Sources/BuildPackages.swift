import EditRunKit
import Foundation
import ToolchainKit

/// The project's pinned packages, read from `Packages.resolved` and the on-device source cache.
struct ProjectPackages: Sendable {
    let inputs: [PackageBuildInput]
    static let none = ProjectPackages(inputs: [])

    /// Every module name a pinned package can introduce: the project's own module must not take one.
    var moduleNames: Set<String> { Set(inputs.flatMap { $0.manifest.targets.map(\.moduleName) }) }
}

struct ProjectPackagesError: Error { let message: String }

/// Collects the stage records of package compiles, which run from the runner's `@Sendable` closure.
final class StageCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [StageResult] = []
    func add(_ stage: StageResult) { lock.lock(); all.append(stage); lock.unlock() }
    var stages: [StageResult] { lock.lock(); defer { lock.unlock() }; return all }
    var milliseconds: Double { stages.reduce(0) { $0 + $1.milliseconds } }

    private var started: [PackageBuildProgress] = []
    func started(_ step: PackageBuildProgress) { lock.lock(); started.append(step); lock.unlock() }

    /// The package modules this build compiled, in order, with each one's compile time. Reused modules never start.
    var compiled: [CompiledPackage] {
        lock.lock(); defer { lock.unlock() }
        return started.map { step in
            let ms = all.first { $0.name == "package \(step.module)" }?.milliseconds ?? 0
            return CompiledPackage(name: step.package, index: step.index, total: step.total, milliseconds: Int(ms.rounded()))
        }
    }
}

extension BuildPipeline {
    /// Extracted sources live under the resolved caches path: the frontend echoes paths exactly as given, so a
    /// `/var` against `/private/var` skew would break diagnostic mapping.
    private var cachesRoot: URL { paths.caches.resolvingSymlinksInPath() }
    var packageSourcesRoot: URL { cachesRoot.appendingPathComponent("Packages") }
    var packageBuildsRoot: URL { cachesRoot.appendingPathComponent("PackageBuilds-\(target.rawValue)") }

    /// Reads the pins and their cached sources. A project without `Packages.resolved` has none; a pin whose sources
    /// aren't on the device (cache cleared) is an error that says how to get them back.
    func loadPackages(projectDirectory: URL) throws -> ProjectPackages {
        let resolved: PackagesResolved
        do { resolved = try PackagesResolved.load(from: projectDirectory) }
        catch let error as PackagesResolvedError { throw ProjectPackagesError(message: error.message) }
        guard !resolved.pins.isEmpty else { return .none }
        let store = PackageSourceStore(root: packageSourcesRoot)
        var inputs: [PackageBuildInput] = []
        for pin in resolved.pins {
            guard let identity = try? PackageURL.normalize(pin.url), let version = SemanticVersion(tag: pin.tag) else {
                throw ProjectPackagesError(message: Self.damaged)
            }
            let tag = PackageTag(name: pin.tag, version: version, commit: pin.commit)
            guard let entry = store.existingEntry(for: identity, tag: tag) else {
                throw ProjectPackagesError(message: "\(identity.repo) \(pin.tag) isn't downloaded on this device. Open Packages from the project menu to download it again.")
            }
            let manifest: PackageManifest
            do { manifest = try store.manifest(in: entry.directory) }
            catch let error as PackageManifestError { throw ProjectPackagesError(message: error.message) }
            inputs.append(PackageBuildInput(identity: identity, tag: tag, directory: entry.directory, manifest: manifest,
                                            products: pin.products,
                                            dependencies: pin.dependencies.compactMap { try? PackageURL.normalize($0) }))
        }
        return ProjectPackages(inputs: inputs)
    }

    private static let damaged = "Packages.resolved is damaged. Remove the packages and add them again."

    /// Builds the plan's modules (cached ones are reused). Each compile is one frontend call with its own log, so a
    /// failure's diagnostics are exactly that package's.
    func buildPackages(_ plan: PackageBuildPlan, env: BuildEnvironment, runDirectory: URL, collector: StageCollector,
                       progress: @escaping @Sendable (PackageBuildProgress) -> Void,
                       log: @escaping @Sendable (String) -> Void) -> PackageBuildResult {
        let runner = PackageBuildRunner(env: env) { step, arguments in
            let stepLog = runDirectory.appendingPathComponent("package-\(step.module).log")
            FileManager.default.createFile(atPath: stepLog.path, contents: nil)
            let stage = Runner.stage("package \(step.module)", args: arguments, logURL: stepLog, log: log) { argc, argv, path in
                otc_frontend(argc, argv, path)
            }
            collector.add(stage)
            return PackageCompileOutput(exitCode: stage.exitCode,
                                        log: (try? String(contentsOf: stepLog, encoding: .utf8)) ?? "")
        }
        return runner.run(plan) { step in
            log("Compiling \(step.package) (\(step.index) of \(step.total))")
            collector.started(step)
            progress(step)
        }
    }
}
