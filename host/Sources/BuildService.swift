import Foundation
import EditRunKit
import ToolchainKit

/// How one build attempt ended.
enum BuildStatus: String, Codable, Sendable {
    case succeeded
    /// The frontend reported errors (see `diagnostics`); nothing was linked or packaged.
    case compileFailed
    case linkFailed
    case packageFailed
    /// A Swift package the project uses failed to compile; the code isn't the user's.
    case dependencyFailed
    /// lld cannot run again in this process; the app must be restarted.
    case needsRestart
    /// Another build was already running; this call did nothing.
    case busy
    /// Snapshot / argument / filesystem problem before the compiler ran.
    case setupFailed
    /// The project's iOS SDK isn't installed (`missingSDKVersion` says which); nothing ran.
    case sdkMissing
}

struct BuildOutcome: Codable, Sendable {
    let status: BuildStatus
    /// Human-readable one-liner for non-compile failures (nil on success and compile errors).
    let message: String?
    let projectID: UUID
    let moduleName: String
    let buildNumber: Int
    /// Phases that ran, in order (frontend, link, package). `launch` is added once the guest shows its first scene.
    var phases: [PhaseTiming]
    let diagnostics: [Diagnostic]
    let guest: GuestPackage?
    let footprintBeforeBytes: UInt64
    let footprintAfterBytes: UInt64
    /// 1 for the first compile in this process (shared with `Runner`).
    let runIndexInProcess: Int
    let runDirectory: String?
    /// The frontend and link were skipped because the sources match the last successful build; only packaging ran.
    var compileSkipped = false
    /// Fingerprint and project-relative path of the executable kept for reuse (set after a successful link or reuse).
    var sourceDigest: String?
    var executablePath: String?
    /// The package modules this build compiled (nil when none, or in outcomes saved before packages existed).
    var compiledPackages: [CompiledPackage]?
    /// For `.sdkMissing`: the SDK version the project asks for.
    var missingSDKVersion: String?

    var succeeded: Bool { status == .succeeded }
    var footprintDeltaBytes: Int64 { Int64(footprintAfterBytes) - Int64(footprintBeforeBytes) }
    var errorCount: Int { diagnostics.filter { $0.severity == .error }.count }
    var runDirectoryURL: URL? { runDirectory.map { URL(fileURLWithPath: $0) } }
}

/// Where the toolchain lives and where builds go.
struct BuildPaths: Sendable {
    let resources: URL
    let frameworks: URL
    let projectsRoot: URL
    let runsRoot: URL
    let caches: URL
    /// Where the iOS SDK comes from: downloaded into Application Support, or bundled in dev builds.
    let sdks: SDKLocator

    var toolchain: ToolchainLayout { ToolchainLayout(resources: resources, frameworks: frameworks, sdks: sdks) }

    /// Whether any SDK for this target is installed.
    var isSDKInstalled: Bool { (try? toolchain.sdkPath(for: Self.target.platform)) != nil }

    /// Whether the SDK `version` is installed for this target. The simulator SDK is bundled and has no versions.
    func isSDKInstalled(version: String) -> Bool {
        (try? toolchain.sdkPath(for: Self.target.platform, projectSDK: version)) != nil
    }

    /// The module cache for builds against the SDK the locator resolves now (probes and the Lab).
    func moduleCache(for target: RunConfig.Target) -> URL {
        ModuleCachePath.url(caches: caches, target: target.rawValue, sdks: sdks, sdkName: target.platform.sdkName)
    }

    static func live() -> BuildPaths {
        let runner = Runner.live()
        return BuildPaths(resources: runner.resources, frameworks: runner.frameworks,
                          projectsRoot: runner.documents.appendingPathComponent("Projects"),
                          runsRoot: runner.documents.appendingPathComponent("runs"), caches: runner.caches, sdks: runner.sdks)
    }

    static var target: RunConfig.Target {
        #if targetEnvironment(simulator)
        .sim
        #else
        .ios
        #endif
    }
}

/// Edit → compile → link → package for one project, one build at a time. The toolchain calls
/// block, so the pipeline runs on its own thread; the actor only guards "one build at a time"
/// and records the project's last result.
actor BuildService {
    private let paths: BuildPaths
    private let target: RunConfig.Target
    private var isBuilding = false

    init(paths: BuildPaths = .live(), target: RunConfig.Target = BuildPaths.target) {
        self.paths = paths
        self.target = target
    }

    /// Never queues: a second call while a build runs returns `.busy` immediately.
    /// `progress` fires when a phase begins (from the build thread); `log` gets each log line.
    func build(projectID: UUID, buildNumber: Int,
               progress: @escaping @Sendable (BuildPhase) -> Void = { _ in },
               packageProgress: @escaping @Sendable (PackageBuildProgress) -> Void = { _ in },
               log: @escaping @Sendable (String) -> Void = { _ in }) async -> BuildOutcome {
        guard !isBuilding else {
            return BuildPipeline.early(.busy, "A build is already running.", projectID: projectID, buildNumber: buildNumber)
        }
        isBuilding = true
        defer { isBuilding = false }
        let pipeline = BuildPipeline(paths: paths, target: target, deviceOS: ProcessInfo.processInfo.operatingSystemVersion)
        let outcome: BuildOutcome = await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                let outcome = ToolchainLock.withLock {
                    pipeline.run(projectID: projectID, buildNumber: buildNumber, progress: progress,
                                     packageProgress: packageProgress, log: log)
                } ?? BuildPipeline.early(.busy, "The compiler is busy (a Lab run is in progress).",
                                         projectID: projectID, buildNumber: buildNumber)
                continuation.resume(returning: outcome)
            }
        }
        pipeline.recordLastBuild(outcome)
        return outcome
    }
}

/// The synchronous body of a build. Value type; everything it touches is passed in.
struct BuildPipeline: Sendable {
    let paths: BuildPaths
    let target: RunConfig.Target
    /// The phone's iOS (the runtime's on the simulator), resolved with the SDK into the deployment target for each build.
    let deviceOS: OperatingSystemVersion

    static let relinkMessage = "Restart the app to build again."
    static let sdkMissingMessage = "Get the iOS SDK to build. Go to Settings > Signing & Runtime > iOS SDK."
    static func projectSDKMissingMessage(_ version: String) -> String {
        "This project uses the iOS \(version) SDK, which isn't installed. Ask the user to download it or switch the project's SDK in Build Settings."
    }
    /// Frameworks whose names a project module must never take (kept even if the SDK slice omits them).
    private static let alwaysReserved: Set<String> = ["Swift", "SwiftUI", "Foundation", "UIKit", "Combine", "Darwin",
                                                       "Dispatch", "Observation", "CoreGraphics", "Builtin", "main"]

    static func early(_ status: BuildStatus, _ message: String, projectID: UUID, buildNumber: Int,
                      module: String = "", footprint: UInt64 = 0) -> BuildOutcome {
        BuildOutcome(status: status, message: message, projectID: projectID, moduleName: module,
                     buildNumber: buildNumber, phases: [], diagnostics: [], guest: nil,
                     footprintBeforeBytes: footprint, footprintAfterBytes: footprint, runIndexInProcess: 0, runDirectory: nil)
    }

    func run(projectID: UUID, buildNumber: Int, progress: @Sendable (BuildPhase) -> Void,
             packageProgress: @escaping @Sendable (PackageBuildProgress) -> Void = { _ in },
             log: @escaping @Sendable (String) -> Void) -> BuildOutcome {
        let fm = FileManager.default
        let store = ProjectStore(root: paths.projectsRoot)
        let footprintBefore = Memory.snapshot()?.physFootprint ?? 0
        func fail(_ status: BuildStatus, _ message: String, module: String = "") -> BuildOutcome {
            log(message)
            return Self.early(status, message, projectID: projectID, buildNumber: buildNumber, module: module,
                              footprint: footprintBefore)
        }
        guard otc_link_can_run_again() != 0 else { return fail(.needsRestart, Self.relinkMessage) }
        let project: Project
        do { project = try store.load(projectID) } catch { return fail(.setupFailed, "Can't load project: \(error.localizedDescription)") }

        let projectSDK = project.build.sdkVersion
        if !paths.isSDKInstalled(version: projectSDK) {
            let message = Self.projectSDKMissingMessage(projectSDK)
            log(message)
            var outcome = Self.early(.sdkMissing, message, projectID: projectID, buildNumber: buildNumber, footprint: footprintBefore)
            outcome.missingSDKVersion = projectSDK
            return outcome
        }

        let projectDir = store.directory(projectID)
        let packages: ProjectPackages
        do { packages = try loadPackages(projectDirectory: projectDir) }
        catch let error as ProjectPackagesError { return fail(.setupFailed, error.message) }
        catch { return fail(.setupFailed, "Can't read the project's packages: \(error.localizedDescription)") }

        let runIndex = ProcessRunCounter.next()
        let module = ModuleName.derive(projectName: project.name, reserved: reservedModuleNames(sdkVersion: projectSDK).union(packages.moduleNames))
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let runDir = paths.runsRoot.appendingPathComponent("\(stamp)-\(module)-b\(buildNumber)")
        let logURL = runDir.appendingPathComponent("log.txt")
        // One resolved string is both the frontend's input prefix and DiagnosticsParser's snapshotDir:
        // the frontend echoes paths exactly as given, so any /var vs /private/var skew breaks mapping.
        let work = paths.caches.appendingPathComponent("Build/\(project.id.uuidString)").resolvingSymlinksInPath()
        let snapshotDir = work.appendingPathComponent("src")
        let object = work.appendingPathComponent("out.o").path
        let output = work.appendingPathComponent("out").path
        let echo: @Sendable (String) -> Void = log

        let sources: [URL]
        do {
            try fm.createDirectory(at: runDir, withIntermediateDirectories: true)
            fm.createFile(atPath: logURL.path, contents: nil)
            try? fm.removeItem(at: work)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            sources = try store.snapshotSources(of: projectID, to: snapshotDir)
        } catch {
            return fail(.setupFailed, "Snapshot failed: \(error.localizedDescription)", module: module)
        }
        let env: BuildEnvironment
        do { env = try buildEnvironment(projectSDK: projectSDK, moduleCache: { ModuleCachePath.url(caches: paths.caches, target: target.rawValue, sdkVersion: $0) }) } catch { return fail(.setupFailed, Self.sdkMissingMessage, module: module) }
        let plan: PackageBuildPlan
        do {
            plan = try PackageBuildPlan.make(
                imports: ImportScanner.modules(in: sources.compactMap { try? String(contentsOf: $0, encoding: .utf8) }),
                packages: packages.inputs, env: env, cacheRoot: packageBuildsRoot)
        } catch let error as PackageBuildPlanError { return fail(.setupFailed, error.message, module: module) }
        catch { return fail(.setupFailed, error.localizedDescription, module: module) }
        let frontendArgs: [String]
        do {
            frontendArgs = try BuildArgs.frontend(sources: sources, moduleName: module, env: env, output: object,
                                                  importPaths: plan.appImportPaths, extraFlags: plan.appClangFlags,
                                                  settings: project.build)
        } catch { return fail(.setupFailed, error.localizedDescription, module: module) }
        let linkArgs = BuildArgs.link(objects: [object] + plan.objectPaths, output: output, env: env)

        // Same sources and toolchain as the last successful build: skip the compiler and reuse its executable.
        let digest = SourceDigest.compute(
            files: sources.compactMap { url in (try? Data(contentsOf: url)).map { (url.lastPathComponent, $0) } },
            salt: digestSalt(module: module, bundleID: project.bundleID, args: frontendArgs + linkArgs)
                + (plan.isEmpty ? [] : ["packages"] + plan.digestSalt))
        let reuse = BuildReuse.decide(digest: digest, last: try? store.lastBuild(projectID), projectDirectory: projectDir,
                                      executableExists: { fm.fileExists(atPath: $0.path) })

        echo("build #\(buildNumber) \(project.name) → module \(module) (run \(runIndex) in this process)")
        echo("target \(env.triple), sdk \(env.sdkVersion); \(project.build.summary)")
        if paths.sdks.sdkVersion(for: target.platform.sdkName) == nil { echo("the SDK doesn't report its version; using \(env.sdkVersion)") }
        var stages: [StageResult] = []
        var phases: [PhaseTiming] = []
        var diagnostics: [Diagnostic] = []
        var guest: GuestPackage?
        var status = BuildStatus.succeeded
        var message: String?

        var compileSkipped = false
        var executablePath: String?
        let packageStages = StageCollector()
        if case .reuse(let cached) = reuse, (try? fm.copyItem(at: cached, to: work.appendingPathComponent("out"))) != nil {
            compileSkipped = true
            executablePath = ".build/\(cached.lastPathComponent)"
            echo("sources unchanged since the last successful build: reusing its executable, not compiling")
        } else {
            progress(.frontend)
            if !plan.isEmpty {
                switch buildPackages(plan, env: env, runDirectory: runDir, collector: packageStages,
                                     progress: packageProgress, log: echo) {
                case .built: break
                case .failed(let step, let exitCode, let stepLog):
                    status = .dependencyFailed
                    phases.append(PhaseTiming(phase: .frontend, milliseconds: packageStages.milliseconds))
                    message = PackageDiagnostics.message(for: step)
                    diagnostics = PackageDiagnostics.diagnostics(log: stepLog, step: step, exitCode: exitCode)
                    echo(message ?? "")
                case .setupFailed(let reason):
                    status = .setupFailed
                    message = reason
                    echo(reason)
                }
                stages += packageStages.stages
            }
        }
        if status == .succeeded && !compileSkipped {
            let frontend = Runner.stage("frontend", args: frontendArgs, logURL: logURL, log: echo) { argc, argv, path in
                otc_frontend(argc, argv, path)
            }
            stages.append(frontend)
            // Package compiles count toward "Compiling": they are frontend calls too.
            phases.append(PhaseTiming(phase: .frontend, milliseconds: frontend.milliseconds + packageStages.milliseconds))
            let frontendLog = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            diagnostics = DiagnosticsParser.parse(log: frontendLog, snapshotDir: snapshotDir.path)
            if frontend.exitCode != 0 || diagnostics.contains(where: { $0.severity == .error }) {
                status = .compileFailed
                if !diagnostics.contains(where: { $0.severity == .error }) {
                    diagnostics.append(Diagnostic(file: nil, line: 0, column: 0, severity: .error,
                                                  message: "The compiler exited with code \(frontend.exitCode). See log.txt."))
                }
            }
        }

        if status == .succeeded && !compileSkipped {
            if otc_link_can_run_again() == 0 {
                status = .needsRestart; message = Self.relinkMessage
            } else {
                progress(.link)
                let link = Runner.stage("link", args: linkArgs, logURL: logURL, log: echo) { argc, argv, path in
                    otc_link(argc, argv, path)
                }
                stages.append(link)
                phases.append(PhaseTiming(phase: .link, milliseconds: link.milliseconds))
                if link.exitCode != 0 {
                    status = otc_link_can_run_again() == 0 ? .needsRestart : .linkFailed
                    message = status == .needsRestart ? Self.relinkMessage : "Link failed (code \(link.exitCode)). See log.txt."
                } else {
                    executablePath = keepExecutable(work.appendingPathComponent("out"), named: module, in: projectDir)
                }
            }
        }

        // Products move into the run directory; packaging reads the copy there.
        if status == .succeeded {
            progress(.package)
            for name in ["out.o", "out"] {
                try? fm.removeItem(at: runDir.appendingPathComponent(name))
                try? fm.copyItem(at: work.appendingPathComponent(name), to: runDir.appendingPathComponent(name))
            }
            let spec = GuestSpec(name: module, bundleId: project.bundleID,
                                 displayName: "\(project.displayName) #\(buildNumber)", buildNumber: buildNumber, target: target, minOS: env.minOS)
            let packaged = BuildPhaseTimer.measure {
                Result {
                    try GuestPackager().package(executable: runDir.appendingPathComponent("out"), spec: spec,
                                                assets: store.assetStore(for: projectID).list().map {
                                                    ($0.name, store.assetStore(for: projectID).directory.appendingPathComponent($0.name))
                                                }, resourceBundles: plan.resourceBundles, into: runDir)
                }
            }
            phases.append(PhaseTiming(phase: .package, milliseconds: packaged.milliseconds))
            switch packaged.value {
            case .success(let g):
                guest = g
                let assetNote = (g.assets?.names.isEmpty ?? true) ? "" : " with \(g.assets!.names.count) asset(s), \(g.assets!.totalBytes) bytes"
                let line = "package: \(g.appName).app bundleId=\(g.bundleId) in \(Int(g.milliseconds)) ms\(assetNote)"
                appendMarker("=== \(line)\n", to: logURL); echo(line)
            case .failure(let error):
                appendMarker("=== package FAILED: \(error)\n", to: logURL)
                if let fixable = BuildFailureMapping.diagnostics(for: error) {
                    // A string catalog the project's own files got wrong: reported like a compile error so the agent fixes it.
                    status = .compileFailed; diagnostics = fixable
                    echo(fixable.map { "\($0.file ?? ""): \($0.message)" }.joined(separator: "\n"))
                } else {
                    status = .packageFailed; message = "Packaging failed: \(error.localizedDescription)"
                    echo(message ?? "")
                }
            }
        }

        if status == .compileFailed {
            echo("\(diagnostics.filter { $0.severity == .error }.count) error(s)")
        }
        let outcome = BuildOutcome(status: status, message: message, projectID: projectID, moduleName: module,
                                   buildNumber: buildNumber, phases: phases, diagnostics: diagnostics, guest: guest,
                                   footprintBeforeBytes: footprintBefore,
                                   footprintAfterBytes: Memory.snapshot()?.physFootprint ?? 0,
                                   runIndexInProcess: runIndex, runDirectory: runDir.path,
                                   compileSkipped: compileSkipped,
                                   sourceDigest: status == .succeeded ? digest : nil,
                                   executablePath: status == .succeeded ? executablePath : nil,
                                   compiledPackages: packageStages.compiled.isEmpty ? nil : packageStages.compiled)
        write(outcome, stages: stages, to: runDir)
        return outcome
    }

    /// Persists the one-line result shown in the project list; failures to persist are logged by the caller's UI only.
    func recordLastBuild(_ outcome: BuildOutcome) {
        guard outcome.runDirectory != nil else { return }  // nothing ran (busy / needs restart / setup)
        let seconds = outcome.phases.reduce(0) { $0 + $1.milliseconds } / 1000
        let summary: String
        switch outcome.status {
        case .succeeded: summary = String(format: "Built #%d in %.1f s", outcome.buildNumber, seconds)
        case .compileFailed: summary = "\(outcome.errorCount) error\(outcome.errorCount == 1 ? "" : "s")"
        default: summary = outcome.message ?? outcome.status.rawValue
        }
        try? ProjectStore(root: paths.projectsRoot).saveLastBuild(
            LastBuild(succeeded: outcome.succeeded, finishedAt: Date(), summary: summary,
                      sourceDigest: outcome.sourceDigest, executablePath: outcome.executablePath), for: outcome.projectID)
    }

    /// Everything outside the sources that changes what the compiler or linker would produce. A mismatch only costs
    /// a recompile, so the host app's version, binary and slice folder are all folded in.
    func digestSalt(module: String, bundleID: String, args: [String]) -> [String] {
        return [module, bundleID, target.rawValue, args.joined(separator: "\n")] + toolchainStamps()
    }

    /// The app's version and the stamps of its binary, toolchain resources and frameworks: what a recompile (and, for
    /// packages, a `.swiftmodule` written by a different compiler) depends on beyond the sources.
    func toolchainStamps() -> [String] {
        ToolchainInfo.stamps(info: Bundle.main.infoDictionary ?? [:], executable: Bundle.main.executableURL,
                             resources: paths.resources, frameworks: paths.frameworks)
    }

    /// Copies the linked executable to `<project>/.build/<name>` for the next build to reuse. Nil if it can't be kept,
    /// which only means the next build compiles.
    private func keepExecutable(_ executable: URL, named name: String, in projectDir: URL) -> String? {
        let fm = FileManager.default
        let dir = projectDir.appendingPathComponent(".build", isDirectory: true)
        let target = dir.appendingPathComponent(name)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try? fm.removeItem(at: target)
            try fm.copyItem(at: executable, to: target)
            return ".build/\(name)"
        } catch { return nil }
    }

    /// Throws `SDKLocatorError.notInstalled` when the SDK for this target isn't installed.
    /// `moduleCache` maps the resolved SDK version to its cache folder, which is created here.
    func buildEnvironment(projectSDK: String, moduleCache: (String) -> URL) throws -> BuildEnvironment {
        let resolved = resolvedTarget(projectSDK: projectSDK)
        let cache = moduleCache(resolved.sdkVersion)
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        return try paths.toolchain.environment(platform: target.platform, minOS: resolved.minOS, sdkVersion: resolved.sdkVersion,
                                               projectSDK: projectSDK, moduleCache: cache,
                                               compilerID: ToolchainInfo.compilerID(stamps: toolchainStamps()))
    }

    /// The deployment target for this build: the phone's iOS capped at the installed SDK.
    func resolvedTarget(projectSDK: String) -> GuestTarget.Resolved {
        paths.toolchain.resolveTarget(platform: target.platform, deviceOS: deviceOS, projectSDK: projectSDK)
    }

    /// Module names importable from the SDK, so a project can't shadow `SwiftUI` or a system framework.
    func reservedModuleNames(sdkVersion: String) -> Set<String> {
        guard let path = try? paths.toolchain.sdkPath(for: target.platform, projectSDK: sdkVersion) else { return Self.alwaysReserved }
        let sdk = URL(fileURLWithPath: path)
        let fm = FileManager.default
        let frameworks = (try? fm.contentsOfDirectory(atPath: sdk.appendingPathComponent("System/Library/Frameworks").path)) ?? []
        let swiftModules = (try? fm.contentsOfDirectory(atPath: sdk.appendingPathComponent("usr/lib/swift").path)) ?? []
        let names = (frameworks + swiftModules).map { ($0 as NSString).deletingPathExtension }
        return Self.alwaysReserved.union(names)
    }

    private func write(_ outcome: BuildOutcome, stages: [StageResult], to dir: URL) {
        struct Payload: Codable { let outcome: BuildOutcome; let stages: [StageResult]; let osVersion: String }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(Payload(outcome: outcome, stages: stages,
                                                  osVersion: ProcessInfo.processInfo.operatingSystemVersionString)) {
            try? data.write(to: dir.appendingPathComponent("result.json"), options: .atomic)
        }
        FileManager.default.createFile(atPath: dir.appendingPathComponent("DONE").path, contents: Data())
    }
}
