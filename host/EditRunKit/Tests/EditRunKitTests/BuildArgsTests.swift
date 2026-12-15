import Testing
import Foundation
@testable import EditRunKit

@Suite struct BuildArgsTests {
    let env = BuildEnvironment(
        triple: "arm64-apple-ios\(testMinOS)", sdk: "/sdk", resourceDir: "/res", moduleCachePath: "/cache",
        pluginServerPath: "/fw/libSwiftInProcPluginServer.dylib", pluginPath: "/fw",
        linkPlatform: "2", minOS: testMinOS, sdkVersion: "18.0", clangRuntime: "/res/clang_rt.a")
    func urls(_ names: [String]) -> [URL] { names.map { URL(fileURLWithPath: "/src/\($0)") } }

    @Test func frontendListsInputsInOrderWithoutPrimaryFile() throws {
        let args = try BuildArgs.frontend(sources: urls(["B.swift", "A.swift", "C.swift"]), moduleName: "Demo", env: env, output: "/o/out.o")
        #expect(!args.contains("-primary-file"))
        let positions = ["/src/B.swift", "/src/A.swift", "/src/C.swift"].map { args.firstIndex(of: $0) }
        #expect(positions.allSatisfy { $0 != nil })
        #expect(positions.compactMap { $0 } == positions.compactMap { $0 }.sorted())
        #expect(args.first == "-c")
        #expect(args.suffix(2) == ["-o", "/o/out.o"])
    }

    @Test func parseAsLibraryToggledByMainSwift() throws {
        let lib = try BuildArgs.frontend(sources: urls(["App.swift"]), moduleName: "D", env: env, output: "o")
        let exe = try BuildArgs.frontend(sources: urls(["main.swift", "A.swift"]), moduleName: "D", env: env, output: "o")
        #expect(lib.contains("-parse-as-library"))
        #expect(!exe.contains("-parse-as-library"))
    }

    /// The frontend defaults cross-import overlays off (swiftc's driver turns them on); without them VideoPlayer, Map and
    /// PhotosPicker, which live in `_AVKit_SwiftUI` and friends, are "not in scope".
    @Test func frontendEnablesCrossImportOverlays() throws {
        let args = try BuildArgs.frontend(sources: urls(["A.swift"]), moduleName: "Demo", env: env, output: "o")
        #expect(args.contains("-enable-cross-import-overlays"))
    }

    @Test func frontendCarriesDiagnosticModuleAndPluginFlags() throws {
        let args = try BuildArgs.frontend(sources: urls(["A.swift"]), moduleName: "Demo", env: env, output: "o")
        func value(after flag: String) -> String? { args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } }
        #expect(value(after: "-diagnostic-style") == "llvm")
        #expect(args.contains("-no-color-diagnostics"))
        #expect(value(after: "-module-name") == "Demo")
        #expect(value(after: "-module-cache-path") == "/cache")
        #expect(value(after: "-in-process-plugin-server-path") == "/fw/libSwiftInProcPluginServer.dylib")
        #expect(value(after: "-plugin-path") == "/fw")
        #expect(value(after: "-target") == "arm64-apple-ios\(testMinOS)")
    }

    @Test func linkCarriesSpike2bFlags() throws {
        let args = BuildArgs.link(object: "/o/out.o", output: "/o/out", env: env)
        for flag in ["-headerpad_max_install_names", "-fixup_chains", "-adhoc_codesign", "-lSystem"] {
            #expect(args.contains(flag), "missing \(flag)")
        }
        #expect(args.contains("/o/out.o"))
        #expect(args.suffix(2) == ["-o", "/o/out"])
    }

    @Test func neverEmitsLLVMOrStatsFlags() throws {
        let all = try BuildArgs.frontend(sources: urls(["A.swift"]), moduleName: "D", env: env, output: "o")
            + BuildArgs.link(object: "o", output: "x", env: env)
        for banned in ["-Xllvm", "-mllvm", "-print-stats"] { #expect(!all.contains(banned)) }
    }

    @Test func zeroFilesThrowsNoSources() {
        #expect(throws: BuildArgsError.noSources) {
            try BuildArgs.frontend(sources: [], moduleName: "D", env: env, output: "o")
        }
    }

    // MARK: multi-module (Swift packages)

    func value(_ args: [String], after flag: String) -> String? {
        args.firstIndex(of: flag).flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
    }

    @Test func moduleEmitsModuleAndObjectInOneArgv() throws {
        let args = try BuildArgs.module(sources: urls(["A.swift", "B.swift"]), moduleName: "WordCore", swiftVersion: 6,
                                        settings: ["-DFOO"], importPaths: ["/pkg/TallyCore", "/pkg/Other"], env: env,
                                        objectOut: "/pkg/WordCore/WordCore.o", moduleOut: "/pkg/WordCore/WordCore.swiftmodule")
        #expect(args.first == "-c")
        #expect(value(args, after: "-emit-module-path") == "/pkg/WordCore/WordCore.swiftmodule")
        #expect(args.suffix(2) == ["-o", "/pkg/WordCore/WordCore.o"])
        #expect(value(args, after: "-module-name") == "WordCore")
        #expect(value(args, after: "-swift-version") == "6")
        #expect(args.contains("-parse-as-library"))
        #expect(args.contains("-DFOO"))
        #expect(args.contains("-enable-cross-import-overlays"))
        #expect(value(args, after: "-target") == "arm64-apple-ios\(testMinOS)")
    }

    @Test func moduleImportPathsKeepDependencyOrder() throws {
        let args = try BuildArgs.module(sources: urls(["A.swift"]), moduleName: "M", swiftVersion: 5, settings: [],
                                        importPaths: ["/d/one", "/d/two"], env: env, objectOut: "o", moduleOut: "m")
        let dirs = args.indices.filter { args[$0] == "-I" }.map { args[$0 + 1] }
        #expect(dirs == ["/d/one", "/d/two"])
    }

    @Test func moduleWithoutSourcesThrows() {
        #expect(throws: BuildArgsError.noSources) {
            try BuildArgs.module(sources: [], moduleName: "M", swiftVersion: 5, settings: [], importPaths: [],
                                 env: env, objectOut: "o", moduleOut: "m")
        }
    }

    @Test func linkPutsEveryObjectBeforeLibSystem() {
        let args = BuildArgs.link(objects: ["/a.o", "/b.o", "/c.o"], output: "/o/out", env: env)
        let lib = args.firstIndex(of: "-lSystem")!
        for obj in ["/a.o", "/b.o", "/c.o"] { #expect(args.firstIndex(of: obj).map { $0 < lib } == true) }
        #expect(args.suffix(2) == ["-o", "/o/out"])
    }

    /// Projects without packages must hash and build exactly as before: the single-object link and the plain frontend
    /// argv are frozen here, so any drift invalidates every user's cached build.
    @Test func noPackagesArgvIsByteIdenticalToTheOriginal() throws {
        #expect(BuildArgs.link(object: "/o/out.o", output: "/o/out", env: env)
                == BuildArgs.link(objects: ["/o/out.o"], output: "/o/out", env: env))
        #expect(BuildArgs.link(object: "/o/out.o", output: "/o/out", env: env) == [
            "-arch", "arm64", "-platform_version", "2", testMinOS, "18.0", "-syslibroot", "/sdk", "-L/sdk/usr/lib/swift",
            "-rpath", "/usr/lib/swift", "/o/out.o", "-lSystem", "/res/clang_rt.a", "-fixup_chains",
            "-headerpad_max_install_names", "-adhoc_codesign", "-o", "/o/out"])
        let plain = try BuildArgs.frontend(sources: urls(["A.swift"]), moduleName: "Demo", env: env, output: "/o/out.o")
        let withEmptyImports = try BuildArgs.frontend(sources: urls(["A.swift"]), moduleName: "Demo", env: env,
                                                      output: "/o/out.o", importPaths: [])
        #expect(plain == withEmptyImports)
        #expect(plain == [
            "-c", "/src/A.swift", "-target", "arm64-apple-ios\(testMinOS)", "-sdk", "/sdk", "-resource-dir", "/res",
            "-module-name", "Demo", "-Onone", "-swift-version", "5", "-module-cache-path", "/cache",
            "-diagnostic-style", "llvm", "-no-color-diagnostics", "-enable-cross-import-overlays", "-parse-as-library",
            "-in-process-plugin-server-path", "/fw/libSwiftInProcPluginServer.dylib", "-plugin-path", "/fw",
            "-o", "/o/out.o"])
    }

    @Test func frontendAddsImportPathsBeforeOutput() throws {
        let args = try BuildArgs.frontend(sources: urls(["A.swift"]), moduleName: "Demo", env: env, output: "/o/out.o",
                                          importPaths: ["/m/one", "/m/two"])
        #expect(args.suffix(2) == ["-o", "/o/out.o"])
        let dirs = args.indices.filter { args[$0] == "-I" }.map { args[$0 + 1] }
        #expect(dirs == ["/m/one", "/m/two"])
    }

    /// The app's own compile takes the `-Xcc` flags of header-only C shims its imports expose; they go before the
    /// output so `-o` stays last.
    @Test func frontendAppendsExtraFlagsBeforeOutput() throws {
        let extra = ["-Xcc", "-fmodule-map-file=/m/module.modulemap"]
        let args = try BuildArgs.frontend(sources: urls(["A.swift"]), moduleName: "Demo", env: env, output: "/o/out.o",
                                          importPaths: ["/m"], extraFlags: extra)
        #expect(args.suffix(2) == ["-o", "/o/out.o"])
        let at = args.firstIndex(of: "-Xcc")
        #expect(at != nil && Array(args[at!...(at! + 1)]) == extra)
    }

    // MARK: per-project build settings

    func frontendArgs(_ settings: BuildSettings) throws -> [String] {
        try BuildArgs.frontend(sources: urls(["A.swift"]), moduleName: "Demo", env: env, output: "/o/out.o", settings: settings)
    }

    @Test func defaultSettingsLeaveTheArgvUnchanged() throws {
        let plain = try BuildArgs.frontend(sources: urls(["A.swift"]), moduleName: "Demo", env: env, output: "/o/out.o")
        #expect(try frontendArgs(.default) == plain)
    }

    @Test func releaseSwapsOnoneForO() throws {
        let args = try frontendArgs(BuildSettings(optimization: .release))
        #expect(args.contains("-O") && !args.contains("-Onone"))
    }

    @Test func swiftModeSetsTheVersionAndSixForcesCompleteChecking() throws {
        let six = try frontendArgs(BuildSettings(swiftMode: .six))
        #expect(value(six, after: "-swift-version") == "6")
        #expect(six.contains("-strict-concurrency=complete"))
        let five = try frontendArgs(.default)
        #expect(value(five, after: "-swift-version") == "5")
        #expect(!five.contains { $0.hasPrefix("-strict-concurrency") })
    }

    @Test func strictConcurrencyEmitsOnlyWhenAboveMinimal() throws {
        #expect(try frontendArgs(BuildSettings(strictConcurrency: .targeted)).contains("-strict-concurrency=targeted"))
        #expect(try frontendArgs(BuildSettings(strictConcurrency: .complete)).contains("-strict-concurrency=complete"))
        #expect(try !frontendArgs(BuildSettings(strictConcurrency: .minimal)).contains { $0.hasPrefix("-strict-concurrency") })
    }

    @Test func customFlagsBecomeDefinesInOrderBeforeOutput() throws {
        let args = try frontendArgs(BuildSettings(customFlags: ["B_FLAG", "A_FLAG"]))
        let defines = args.indices.filter { args[$0] == "-D" }.map { args[$0 + 1] }
        #expect(defines == ["B_FLAG", "A_FLAG"])
        #expect(args.suffix(2) == ["-o", "/o/out.o"])
    }

    /// The build cache is salted with these args, so every setting must change them.
    @Test func everyNonDefaultSettingChangesTheArgv() throws {
        let base = try frontendArgs(.default)
        let variants = [BuildSettings(swiftMode: .six), BuildSettings(strictConcurrency: .targeted),
                        BuildSettings(strictConcurrency: .complete), BuildSettings(optimization: .release),
                        BuildSettings(customFlags: ["X"])]
        for v in variants { #expect(try frontendArgs(v) != base) }
        #expect(Set(try variants.map { try frontendArgs($0) }).count == variants.count)
    }

    @Test func packageModulesIgnoreProjectSettings() throws {
        let args = try BuildArgs.module(sources: urls(["A.swift"]), moduleName: "M", swiftVersion: 5, settings: [],
                                        importPaths: [], env: env, objectOut: "o", moduleOut: "m")
        #expect(args.contains("-Onone") && !args.contains("-O"))
        #expect(value(args, after: "-swift-version") == "5")
        #expect(!args.contains { $0.hasPrefix("-strict-concurrency") } && !args.contains("-D"))
    }
}

@Suite struct ToolchainStampTests {
    @Test func theCompilerIDChangesWhenAnyStampChanges() {
        let base = ToolchainInfo.compilerID(stamps: ["1.0/7", "100/5000", "-", "-"])
        #expect(ToolchainInfo.compilerID(stamps: ["1.0/7", "100/5000", "-", "-"]) == base)
        #expect(ToolchainInfo.compilerID(stamps: ["1.0/8", "100/5000", "-", "-"]) != base)
        #expect(ToolchainInfo.compilerID(stamps: ["1.0/7", "100/5001", "-", "-"]) != base)
        #expect(ToolchainInfo.compilerID(stamps: ["1.0/7", "100/5000", "-", "9/9"]) != base)
    }

    @Test func theCompilerIDStillNamesTheCompilerVersion() {
        #expect(ToolchainInfo.compilerID(stamps: []).hasPrefix(ToolchainInfo.swiftVersion))
    }

    @Test func aFileStampChangesWhenTheFileChangesAndIsADashWhenItIsMissing() throws {
        let dir = try makeScratchDirectory()
        let file = dir.appendingPathComponent("frontend")
        try Data(repeating: 1, count: 10).write(to: file)
        let before = ToolchainInfo.fileStamp(file)
        try Data(repeating: 1, count: 11).write(to: file)
        #expect(ToolchainInfo.fileStamp(file) != before)
        #expect(ToolchainInfo.fileStamp(dir.appendingPathComponent("missing")) == "-")
        #expect(ToolchainInfo.fileStamp(nil) == "-")
    }

    @Test func stampsFoldInTheBundleVersionAndEachToolchainPart() throws {
        let dir = try makeScratchDirectory()
        let info: [String: Any] = ["CFBundleShortVersionString": "1.2", "CFBundleVersion": "34"]
        let stamps = ToolchainInfo.stamps(info: info, executable: dir, resources: dir, frameworks: nil)
        #expect(stamps.count == 4)
        #expect(stamps[0] == "1.2/34")
        #expect(stamps[3] == "-")
        let newer = ToolchainInfo.stamps(info: ["CFBundleShortVersionString": "1.2", "CFBundleVersion": "35"], executable: dir, resources: dir, frameworks: nil)
        #expect(newer != stamps)
    }
}
