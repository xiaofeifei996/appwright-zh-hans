import EditRunKit
import Foundation
import Observation
import UIKit

/// Settings → Diagnostics → Framework probe: builds the bundled `fwprobe.swift` as a normal guest project, launches it,
/// and collects what it reported into `Documents/runs/<stamp>-fwprobe/` (shared with the runs export).
/// The parsing and file writing are `FrameworkProbeCollector` (unit-tested in EditRunKit); this is the glue.
@MainActor @Observable
final class FrameworkProbeRunner {
    enum Phase: Equatable {
        case idle
        case building
        case running
        case finished
    }

    private(set) var phase: Phase = .idle
    private(set) var status = ""
    private(set) var record: FrameworkProbeRecord?

    private let env: EditorEnvironment
    private let paths: BuildPaths
    private var runFolder: URL?
    private var captureDirectory: URL?
    private var header: FrameworkProbeCollector.Header?

    private static let projectKey = "frameworkProbeProjectID"
    private static let projectName = "FrameworkProbe"
    private static let sourceName = "App.swift"

    init(env: EditorEnvironment, paths: BuildPaths = .live()) {
        self.env = env
        self.paths = paths
    }

    var isBusy: Bool { phase == .building || phase == .running }

    func start() {
        guard !isBusy else { return }
        record = nil
        phase = .building
        status = "Building the probe…"
        Task { await run() }
    }

    /// Reads the guest's output so far (live, or the copy the launcher made when it ended) and writes the run folder.
    func collect() {
        guard let header, let runFolder, phase == .running || phase == .finished else { return }
        let data = captureDirectory
            .flatMap { try? Data(contentsOf: $0.appendingPathComponent(GuestCaptureLocation.logFileName)) }
            ?? (try? Data(contentsOf: runFolder.appendingPathComponent("guest-output.txt")))
        do {
            let collected = try FrameworkProbeCollector.collect(log: data, header: header, into: runFolder)
            record = collected
            if collected.finished { phase = .finished; status = "Done. Results are in Settings → Share runs." }
            else { status = "\(collected.steps.count) of \(FrameworkProbeStepName.allCases.count) steps reported so far." }
        } catch {
            status = "Couldn't write the results: \(error.localizedDescription)"
        }
    }

    // MARK: Run

    private func run() async {
        guard let model = env.builder as? ProjectBuildModel else { status = "Builder isn't the real pipeline"; phase = .idle; return }
        let startedAt = Date()
        let projectID: UUID
        do { projectID = try prepareProject() } catch {
            status = "Couldn't set up the probe project: \(error.localizedDescription)"
            phase = .idle
            return
        }
        let cold = !Self.moduleCacheHasAVFoundation(paths.moduleCache(for: BuildPaths.target))
        let clock = ContinuousClock()
        let buildStart = clock.now
        let outcome = await model.build(projectID: projectID, launch: false)
        let seconds = buildStart.duration(to: clock.now).seconds
        // Refused (a build is running, or a restart is needed): nothing was built, so there is nothing to record.
        guard let outcome, outcome.status != .busy else {
            status = model.notice ?? "Another build is running. Try again when it finishes."
            phase = .idle
            return
        }
        let folder = env.documents.appendingPathComponent("runs")
            .appendingPathComponent(FrameworkProbeCollector.runFolderName(at: startedAt))
        runFolder = folder
        let baseHeader = FrameworkProbeCollector.Header(
            startedAt: startedAt, osVersion: UIDevice.current.systemVersion, deviceModel: Self.deviceModel(),
            buildSeconds: seconds, coldModuleCache: cold, buildFailed: false)
        guard outcome.succeeded else {
            var failed = baseHeader
            failed.buildFailed = true
            header = failed
            record = try? FrameworkProbeCollector.collect(log: nil, header: failed, into: folder)
            status = "Build failed: \(outcome.message ?? outcome.diagnostics.first?.message ?? "see the build log")"
            phase = .finished
            return
        }
        header = baseHeader
        phase = .running
        status = "Answer each prompt in the probe app, then come back and tap Collect results."
        let launch = await model.launchOnce(build: outcome, runDirectory: folder)
        captureDirectory = model.launcher.captureDirectory
        if launch?.outcome != .launched {
            let reason = launch?.outcome.rawValue ?? "refused"
            phase = .finished
            collect()
            status = "The probe didn't launch (\(reason))."
        }
    }

    /// The probe is a real project with the bundled source as its only file, rewritten each run so the bundle wins.
    private func prepareProject() throws -> UUID {
        guard let url = Bundle.main.url(forResource: "fwprobe", withExtension: "swift", subdirectory: "Samples") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let source = try String(contentsOf: url, encoding: .utf8)
        let defaults = UserDefaults.standard
        let id: UUID
        if let saved = defaults.string(forKey: Self.projectKey).flatMap(UUID.init), (try? env.store.load(saved)) != nil {
            id = saved
        } else {
            id = try env.store.create(name: Self.projectName).id
            defaults.set(id.uuidString, forKey: Self.projectKey)
        }
        try env.store.replaceSources(of: id, with: [(Self.sourceName, source)])
        return id
    }

    private static func moduleCacheHasAVFoundation(_ cache: URL) -> Bool {
        guard let walker = FileManager.default.enumerator(at: cache, includingPropertiesForKeys: nil) else { return false }
        return walker.contains { ($0 as? URL)?.lastPathComponent.hasPrefix("AVFoundation-") == true }
    }

    private static func deviceModel() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

private extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
