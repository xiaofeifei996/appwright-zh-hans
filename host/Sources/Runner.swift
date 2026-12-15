import Foundation
import os
import EditRunKit
import ToolchainKit

/// What to compile, for which platform, with which module-cache state.
struct RunConfig: Codable, Sendable {
    enum Sample: String, Codable, CaseIterable, Sendable {
        case hello, app, macros
    }
    enum Target: String, Codable, CaseIterable, Sendable {
        case ios, sim
        var platform: BuildPlatform { self == .ios ? .device : .simulator }
    }
    enum Cache: String, Codable, CaseIterable, Sendable { case cold, warm }

    var sample: Sample = .hello
    var target: Target = .ios
    var cache: Cache = .cold
    var bundleIdMode: BundleIdMode = .fixed

    func triple(minOS: String) -> String { target == .ios ? "arm64-apple-ios\(minOS)" : "arm64-apple-ios\(minOS)-simulator" }
    var sdkName: String { target == .ios ? "iphoneos" : "iphonesimulator" }
    var linkPlatform: String { target == .ios ? "ios" : "ios-simulator" }
    var clangRT: String { target == .ios ? "libclang_rt.ios.a" : "libclang_rt.iossim.a" }

    /// Parses `-autorun hello|app|macros -target ios|sim -cache cold|warm [-bundle-id fixed|perBuild]`;
    /// nil without -autorun.
    static func fromLaunchArguments(_ args: [String]) -> RunConfig? {
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let sample = value("-autorun").flatMap(Sample.init(rawValue:)) else { return nil }
        return RunConfig(sample: sample,
                         target: value("-target").flatMap(Target.init(rawValue:)) ?? .ios,
                         cache: value("-cache").flatMap(Cache.init(rawValue:)) ?? .cold,
                         bundleIdMode: value("-bundle-id").flatMap(BundleIdMode.init(rawValue:)) ?? .fixed)
    }
}

struct StageResult: Codable, Sendable {
    let name: String
    let exitCode: Int32
    let milliseconds: Double
    let peakFootprintBytes: UInt64
    let minAvailableBytes: UInt64
}

struct RunResult: Codable, Sendable {
    let config: RunConfig
    /// 1 for the first compile in this process. The ledger peak is process-lifetime,
    /// so only runIndexInProcess == 1 gives a clean ledgerPeakFootprintBytes.
    let runIndexInProcess: Int
    let stages: [StageResult]
    let ledgerPeakFootprintBytes: UInt64
    let availableAtStartBytes: UInt64
    let outputBytes: UInt64?
    let moduleCacheBytes: UInt64
    /// Only the Lab's explicit spawn-probe button fills this; compile runs no longer probe.
    let spawnProbe: SpawnProbe.Result?
    /// phys_footprint once both stages returned (what Gate 0 compares across runs).
    let footprintAfterBytes: UInt64
    /// lld's canRunAgain after this run's link (otc_link_can_run_again); false means no further builds this process.
    let linkCanRunAgain: Bool
    /// SHA-256 of `out` with the code signature excluded, and of `out.o`; nil if the file is missing/unparseable.
    let outSHA256: String?
    let objectSHA256: String?
    let osVersion: String
    /// Spike 2b: the linked output wrapped as `<Name>.app` + IPA (nil if link or packaging failed).
    let guest: GuestPackage?
    let packageError: String?
    let succeeded: Bool
    let runDirectory: String
}

/// Runs frontend + link in-process and writes Documents/runs/<id>/{log.txt,result.json,DONE}.
struct Runner: Sendable {
    let resources: URL
    /// Holds the re-tagged Xcode macro plugins + Apple's in-proc plugin server (spike 2a).
    let frameworks: URL
    let documents: URL
    let caches: URL
    let sdks: SDKLocator

    /// Where this target's module cache lives for the SDK a build would use now.
    func moduleCache(for target: RunConfig.Target) -> URL {
        ModuleCachePath.url(caches: caches, target: target.rawValue, sdks: sdks, sdkName: target.platform.sdkName)
    }

    static func live() -> Runner {
        let fm = FileManager.default
        let resources = Bundle.main.resourceURL!
        return Runner(resources: resources,
                      frameworks: Bundle.main.privateFrameworksURL!,
                      documents: fm.urls(for: .documentDirectory, in: .userDomainMask)[0],
                      caches: fm.urls(for: .cachesDirectory, in: .userDomainMask)[0],
                      sdks: SDKLocator(sdkRoot: SDKLocator.defaultRoot(fileManager: fm), bundleResources: resources,
                                       catalog: AppCatalog.shared))
    }

    /// Fixed per sample+target so every path lld/the frontend embed is identical across runs;
    /// the products are copied into the run directory afterwards.
    func buildDirectory(for config: RunConfig) -> URL {
        caches.appendingPathComponent("Build/\(config.sample.rawValue)-\(config.target.rawValue)")
    }

    /// `runDirectory` overrides the default timestamped directory under Documents/runs;
    /// `package: false` stops after the link (Gate 0 only needs the Mach-O).
    func run(_ config: RunConfig, buildNumber: Int, runDirectory: URL? = nil, package shouldPackage: Bool = true,
             log: @Sendable (String) -> Void) -> RunResult {
        ToolchainLock.withLock {
            runLocked(config, buildNumber: buildNumber, runDirectory: runDirectory, package: shouldPackage, log: log)
        } ?? busyResult(config, log: log)
    }

    /// Returned (not queued) when a `BuildService` build or another run holds the toolchain.
    private func busyResult(_ config: RunConfig, log: @Sendable (String) -> Void) -> RunResult {
        log("toolchain busy: another build is running; try again when it finishes")
        return RunResult(config: config, runIndexInProcess: 0, stages: [], ledgerPeakFootprintBytes: 0,
                         availableAtStartBytes: 0, outputBytes: nil, moduleCacheBytes: 0, spawnProbe: nil,
                         footprintAfterBytes: Memory.snapshot()?.physFootprint ?? 0,
                         linkCanRunAgain: otc_link_can_run_again() != 0, outSHA256: nil, objectSHA256: nil,
                         osVersion: ProcessInfo.processInfo.operatingSystemVersionString, guest: nil,
                         packageError: "toolchain busy", succeeded: false,
                         runDirectory: documents.appendingPathComponent("runs").path)
    }

    private func runLocked(_ config: RunConfig, buildNumber: Int, runDirectory: URL?, package shouldPackage: Bool,
                           log: @Sendable (String) -> Void) -> RunResult {
        let runIndex = ProcessRunCounter.next()
        let fm = FileManager.default
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let dir = runDirectory ?? documents.appendingPathComponent("runs/\(stamp)-\(config.sample.rawValue)-\(config.target.rawValue)-\(config.cache.rawValue)")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let logURL = dir.appendingPathComponent("log.txt")
        fm.createFile(atPath: logURL.path, contents: nil)

        let moduleCache = moduleCache(for: config.target)
        if config.cache == .cold { try? fm.removeItem(at: moduleCache) }
        try? fm.createDirectory(at: moduleCache, withIntermediateDirectories: true)

        // Without the SDK the frontend fails on the missing path and the log says why.
        let sdk = (try? sdks.sdkPath(for: config.sdkName)) ?? resources.appendingPathComponent("SDK/\(config.sdkName)").path
        let res = resources.appendingPathComponent("ResourceDir").path
        let resolved = GuestTarget.resolve(platform: config.target.platform, deviceOS: ProcessInfo.processInfo.operatingSystemVersion,
                                           sdkVersion: sdks.sdkVersion(for: config.sdkName))
        log("target \(config.triple(minOS: resolved.minOS)), sdk \(resolved.sdkVersion)")
        let build = buildDirectory(for: config)
        try? fm.removeItem(at: build)
        try? fm.createDirectory(at: build, withIntermediateDirectories: true)
        let source = resources.appendingPathComponent("Samples/\(config.sample.rawValue).swift").path
        let object = build.appendingPathComponent("out.o").path
        let output = build.appendingPathComponent("out").path

        var frontendArgs = ["-c", "-primary-file", source, "-target", config.triple(minOS: resolved.minOS),
                            "-sdk", sdk, "-resource-dir", res, "-module-name", config.sample.rawValue,
                            "-Onone", "-swift-version", "5", "-module-cache-path", moduleCache.path]
        if config.sample != .hello { frontendArgs.append("-parse-as-library") }
        // Macros: the frontend dlopens Apple's server, which dlopens plugins from -plugin-path.
        frontendArgs += ["-in-process-plugin-server-path", frameworks.appendingPathComponent("libSwiftInProcPluginServer.dylib").path,
                         "-plugin-path", frameworks.path]
        frontendArgs += ["-o", object]

        // Spike 2b: LiveContainer adds load commands to the guest (LC_ID_DYLIB, rpaths, its
        // TweakLoader), so leave header room. Ad-hoc sign on both targets so ZSign re-signs
        // an existing LC_CODE_SIGNATURE like any App Store binary instead of adding one.
        var linkArgs = ["-arch", "arm64", "-platform_version", config.linkPlatform, resolved.minOS, resolved.sdkVersion,
                        "-syslibroot", sdk, "-L\(sdk)/usr/lib/swift", "-rpath", "/usr/lib/swift",
                        object, "-lSystem", "\(res)/\(config.clangRT)", "-fixup_chains",
                        "-headerpad_max_install_names", "-adhoc_codesign", "-o", output]

        let availableAtStart = Memory.available()
        log("run #\(runIndex) in this process")

        var stages: [StageResult] = []
        let frontend = Self.stage("frontend", args: frontendArgs, logURL: logURL, log: log) { argc, argv, path in
            otc_frontend(argc, argv, path)
        }
        stages.append(frontend)
        if frontend.exitCode == 0 {
            stages.append(Self.stage("link", args: linkArgs, logURL: logURL, log: log) { argc, argv, path in
                otc_link(argc, argv, path)
            })
        }

        let outputBytes = (try? fm.attributesOfItem(atPath: output)[.size] as? NSNumber)?.uint64Value
        let linked = stages.count == 2 && stages.allSatisfy { $0.exitCode == 0 } && outputBytes != nil
        let footprintAfter = Memory.snapshot()?.physFootprint ?? 0
        let outHash = (try? Data(contentsOf: URL(fileURLWithPath: output))).flatMap { try? MachOHash.sha256(excludingCodeSignature: $0) }
        let objectHash = (try? Data(contentsOf: URL(fileURLWithPath: object))).map { MachOHash.sha256Hex(of: $0) }
        // Products move into the run directory; guest packaging reads the copy there.
        let runOut = dir.appendingPathComponent("out").path
        for name in ["out.o", "out"] {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
            try? fm.copyItem(at: build.appendingPathComponent(name), to: dir.appendingPathComponent(name))
        }
        let packaged = linked && shouldPackage
            ? package(runOut, config: config, buildNumber: buildNumber, minOS: resolved.minOS, into: dir, logURL: logURL, log: log) : nil
        let result = RunResult(
            config: config, runIndexInProcess: runIndex, stages: stages,
            ledgerPeakFootprintBytes: Memory.snapshot()?.ledgerPeak ?? 0,
            availableAtStartBytes: availableAtStart,
            outputBytes: outputBytes,
            moduleCacheBytes: directorySize(moduleCache),
            spawnProbe: nil,
            footprintAfterBytes: footprintAfter,
            linkCanRunAgain: otc_link_can_run_again() != 0,
            outSHA256: outHash,
            objectSHA256: objectHash,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            guest: packaged.flatMap { try? $0.get() },
            packageError: packaged.flatMap { if case .failure(let e) = $0 { return "\(e)" } else { return nil } },
            succeeded: linked,
            runDirectory: dir.path)
        write(result, to: dir)
        return result
    }

    static func stage(_ name: String, args: [String], logURL: URL, log: @Sendable (String) -> Void,
                       call: (Int32, UnsafePointer<UnsafePointer<CChar>?>, UnsafePointer<CChar>) -> Int32) -> StageResult {
        appendMarker("\n=== \(name): \(args.joined(separator: " "))\n", to: logURL)
        log("\(name)…")
        let sampler = FootprintSampler()
        sampler.start()
        let clock = ContinuousClock()
        let start = clock.now
        let rc = withCStrings(args) { argv in
            logURL.path.withCString { call(Int32(args.count), argv, $0) }
        }
        let elapsed = start.duration(to: clock.now)
        let mem = sampler.stop()
        let ms = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
        appendMarker("=== \(name) exit \(rc) in \(Int(ms)) ms, peak footprint \(mem.peak / 1_048_576) MB\n", to: logURL)
        log("\(name): rc=\(rc) \(Int(ms)) ms, peak \(mem.peak / 1_048_576) MB")
        return StageResult(name: name, exitCode: rc, milliseconds: ms,
                           peakFootprintBytes: mem.peak, minAvailableBytes: mem.minAvailable)
    }

    private func package(_ output: String, config: RunConfig, buildNumber: Int, minOS: String, into dir: URL,
                         logURL: URL, log: @Sendable (String) -> Void) -> Result<GuestPackage, Error> {
        let result = Result { try GuestPackager().package(executable: URL(fileURLWithPath: output),
                                                          spec: GuestSpec(sample: config, buildNumber: buildNumber, minOS: minOS), into: dir) }
        let line: String
        switch result {
        case .success(let g):
            line = "package: \(g.appName).app bundleId=\(g.bundleId) in \(Int(g.milliseconds)) ms"
        case .failure(let e):
            line = "package FAILED: \(e)"
        }
        appendMarker("=== \(line)\n", to: logURL)
        log(line)
        return result
    }

    private func write(_ result: RunResult, to dir: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) {
            try? data.write(to: dir.appendingPathComponent("result.json"), options: .atomic)
        }
        FileManager.default.createFile(atPath: dir.appendingPathComponent("DONE").path, contents: Data())
    }
}

/// Counts compile runs in this process (see RunResult.runIndexInProcess).
enum ProcessRunCounter {
    private static let count = OSAllocatedUnfairLock(initialState: 0)
    static func next() -> Int { count.withLock { $0 += 1; return $0 } }
}

func appendMarker(_ text: String, to url: URL) {
    guard let handle = try? FileHandle(forWritingTo: url) else { return }
    defer { try? handle.close() }
    _ = try? handle.seekToEnd()
    try? handle.write(contentsOf: Data(text.utf8))
    try? handle.synchronize()
}

func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>) -> R) -> R {
    let duplicated = strings.map { strdup($0) }
    defer { duplicated.forEach { free($0) } }
    let pointers = duplicated.map { UnsafePointer<CChar>($0) }
    return pointers.withUnsafeBufferPointer { body($0.baseAddress!) }
}

private func directorySize(_ url: URL) -> UInt64 {
    let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey]
    guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
    return e.compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: Set(keys)).totalFileAllocatedSize } }
        .reduce(0) { $0 + UInt64($1) }
}
