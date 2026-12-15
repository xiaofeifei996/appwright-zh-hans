import Foundation
import Testing
@testable import EditRunKit

private let env = BuildEnvironment(
    triple: "arm64-apple-ios\(testMinOS)", sdk: "/sdk", resourceDir: "/res", moduleCachePath: "/cache",
    pluginServerPath: "/fw/p.dylib", pluginPath: "/fw", linkPlatform: "2", minOS: testMinOS, sdkVersion: "18.0",
    clangRuntime: "/res/clang_rt.a", compilerID: "swiftlang-test")
private let swiftFile = "public let x = 1\n"

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var modules: [String] = []
    private(set) var progress: [String] = []
    var failing: String?
    private(set) var accessorsSeenAtCompile: [String] = []
    func compile(_ step: PackageBuildStep, _ args: [String]) -> PackageCompileOutput {
        lock.lock(); defer { lock.unlock() }
        modules.append(step.module)
        if let bundle = step.resourceBundle, let url = step.sources.last,
           let text = try? String(contentsOf: url, encoding: .utf8), text == bundle.accessorSource { accessorsSeenAtCompile.append(step.module) }
        if step.module == failing { return PackageCompileOutput(exitCode: 1, log: "x.swift:1:1: error: boom") }
        // Behave like the frontend: write both products.
        try? Data("m".utf8).write(to: step.moduleFile)
        try? Data("o".utf8).write(to: step.objectFile)
        return PackageCompileOutput(exitCode: 0, log: "")
    }
    func report(_ p: PackageBuildProgress) { lock.lock(); progress.append("\(p.package) \(p.module) \(p.index)/\(p.total)"); lock.unlock() }
}

private func planFixture(tag: String = "1.0.0") throws -> PackageBuildPlan {
    let cache = try makeScratchDirectory()
    let manifest = try PackageManifest.parse("""
    // swift-tools-version:5.9
    import PackageDescription
    let package = Package(name: "Kit", products: [.library(name: "Kit", targets: ["Kit"])],
      targets: [.target(name: "_Shims"), .target(name: "Core"), .target(name: "Kit", dependencies: ["_Shims", "Core"])])
    """)
    let package = PackageBuildInput(
        identity: PackageIdentity(owner: "o", repo: "kit"), tag: PackageTag(name: tag, version: SemanticVersion(tag: tag)!, commit: nil),
        directory: try makePackageTree(["Sources/Core/c.swift": swiftFile, "Sources/Kit/k.swift": swiftFile,
                                        "Sources/_Shims/s.c": "#include \"s.h\"\n", "Sources/_Shims/include/s.h": "static inline int f(void){return 1;}\n"]),
        manifest: manifest, products: ["Kit"], dependencies: [])
    return try PackageBuildPlan.make(imports: ["Kit"], packages: [package], env: env, cacheRoot: cache)
}

@Suite struct PackageBuildRunnerTests {
    @Test func compilesEachSwiftStepInOrderAndWritesTheShimMap() throws {
        let plan = try planFixture()
        let recorder = Recorder()
        let result = PackageBuildRunner(env: env, compile: recorder.compile).run(plan, progress: recorder.report)
        #expect(result == .built(compiled: ["_Shims", "Core", "Kit"], reused: []))
        #expect(recorder.modules == ["Core", "Kit"], "a shim is never given to the compiler")
        let shim = plan.steps.first { $0.kind == .headerOnlyC }!
        let map = try String(contentsOf: shim.directory.appendingPathComponent("module.modulemap"), encoding: .utf8)
        #expect(map == "module _Shims {\n  header \"s.h\"\n  export *\n}\n")
        #expect(FileManager.default.fileExists(atPath: shim.directory.appendingPathComponent("s.h").path))
        #expect(plan.steps.allSatisfy { FileManager.default.fileExists(atPath: $0.marker.path) })
    }

    @Test func progressNamesThePackageAndCountsOnlyWorkThatRuns() throws {
        let plan = try planFixture()
        let recorder = Recorder()
        _ = PackageBuildRunner(env: env, compile: recorder.compile).run(plan, progress: recorder.report)
        #expect(recorder.progress == ["Kit Core 1/2", "Kit Kit 2/2"], "the shim is bookkeeping, not a compile")
    }

    @Test func aSecondRunReusesEverythingAndNeverCompiles() throws {
        let plan = try planFixture()
        let first = Recorder()
        _ = PackageBuildRunner(env: env, compile: first.compile).run(plan, progress: { _ in })
        let second = Recorder()
        let result = PackageBuildRunner(env: env, compile: second.compile).run(plan, progress: second.report)
        #expect(second.modules.isEmpty)
        #expect(second.progress.isEmpty)
        #expect(result == .built(compiled: [], reused: ["_Shims", "Core", "Kit"]))
    }

    @Test func aFailureStopsTheRunReportsTheStepAndLeavesNoMarker() throws {
        let plan = try planFixture()
        let recorder = Recorder()
        recorder.failing = "Core"
        let result = PackageBuildRunner(env: env, compile: recorder.compile).run(plan, progress: { _ in })
        guard case .failed(let step, let exitCode, let log) = result else { Issue.record("\(result)"); return }
        #expect(step.module == "Core" && exitCode == 1 && log.contains("boom"))
        #expect(recorder.modules == ["Core"], "Kit never ran")
        #expect(!FileManager.default.fileExists(atPath: step.marker.path))
        // The next run retries it rather than treating the half-written directory as built.
        recorder.failing = nil
        #expect(PackageBuildRunner(env: env, compile: recorder.compile).run(plan, progress: { _ in }) == .built(compiled: ["Core", "Kit"], reused: ["_Shims"]))
    }

    @Test func aCompileThatSucceedsWithoutProducingFilesIsAFailure() throws {
        let plan = try planFixture()
        let result = PackageBuildRunner(env: env, compile: { _, _ in PackageCompileOutput(exitCode: 0, log: "") }).run(plan, progress: { _ in })
        guard case .failed(let step, _, let log) = result else { Issue.record("\(result)"); return }
        #expect(step.module == "Core")
        #expect(log.contains("didn't produce"))
    }
}


@Suite struct PackageBuildRunnerResourceTests {
    @Test func runnerWritesAccessorBeforeCompile() throws {
        let manifest = try PackageManifest.parse("""
        // swift-tools-version:5.9
        import PackageDescription
        let package = Package(name: "Kit", products: [.library(name: "Kit", targets: ["Kit"])],
          targets: [.target(name: "Kit", resources: [.process("R")]), .target(name: "Plain")])
        """)
        let package = PackageBuildInput(
            identity: PackageIdentity(owner: "o", repo: "kit"), tag: PackageTag(name: "1.0.0", version: SemanticVersion(tag: "1.0.0")!, commit: nil),
            directory: try makePackageTree(["Sources/Kit/k.swift": swiftFile, "Sources/Kit/R/a.txt": "x", "Sources/Plain/p.swift": swiftFile]),
            manifest: manifest, products: ["Kit"], dependencies: [])
        let plan = try PackageBuildPlan.make(imports: ["Kit"], packages: [package], env: env, cacheRoot: try makeScratchDirectory())
        let recorder = Recorder()
        let result = PackageBuildRunner(env: env, compile: recorder.compile).run(plan, progress: recorder.report)
        #expect(result == .built(compiled: ["Kit"], reused: []))
        #expect(recorder.accessorsSeenAtCompile == ["Kit"])
    }
}
