import Foundation
import Observation
import EditRunKit

/// What the UI binds to for Build & Run. One model per app; the build itself is serialised by `BuildService`.
@MainActor @Observable
final class ProjectBuildModel {
    enum State: Equatable, Sendable {
        case idle
        /// A build is running and has reached this phase (`frontend` → `link` → `package`).
        case building(BuildPhase)
    }

    // MARK: Observable state

    private(set) var state = State.idle
    /// The package being compiled right now (during `building(.frontend)`); nil otherwise.
    private(set) var packageProgress: PackageBuildProgress?
    /// Project the diagnostics / outcome below belong to (nil before the first build).
    private(set) var activeProjectID: UUID?
    /// Per-phase timings of the latest build.
    private(set) var phaseTimings: [PhaseTiming] = []
    /// Diagnostics of the latest build (errors and warnings; empty while a build runs and after a clean build).
    private(set) var diagnostics: [Diagnostic] = []
    private(set) var lastOutcome: BuildOutcome?
    /// Builds that ran the compiler in this process (excludes `.busy` / refused calls).
    private(set) var buildCount = 0
    /// One-line message for non-compile problems ("Restart the app to build again.", …); nil otherwise.
    private(set) var notice: String?
    /// Compact build + launch log, newest last.
    private(set) var log = ""
    /// True for good once lld can't run again in this process.
    private(set) var needsRestart = false

    /// Launch the guest in the embedded runtime after a successful build (default on). Turn off for build-only runs.
    var launchesAfterBuild = true
    /// The UI sets this to save and await any debounced editor autosave; called before every snapshot.
    var flushPendingEdits: (@MainActor () async -> Void)?

    /// Footprint change (after − before) of the latest build, nil before the first.
    var lastFootprintDeltaBytes: Int64? { lastOutcome.map(\.footprintDeltaBytes) }
    var isBuilding: Bool { state != .idle }
    /// False while building and once a restart is required.
    var canBuild: Bool { state == .idle && !needsRestart }
    /// Where the launch of the latest build stands. Follows the guest after launch (running, then crashed…).
    var launchStatus: LaunchStatus {
        if isBuilding { return .none }
        if launchesInFlight > 0 { return .preparing }
        guard let report = launcher.lastReport, report.projectID == activeProjectID,
              report.record.build == lastOutcome?.guest?.buildNumber else { return .none }
        return LaunchStatus(report.record)
    }

    /// The crash behind `launchStatus`, once the guest's capture files are read.
    var launchCrash: GuestCrashReport? {
        guard let detail = launcher.lastCrash, detail.projectID == activeProjectID,
              detail.build == lastOutcome?.guest?.buildNumber else { return nil }
        return detail.report
    }

    // MARK: Dependencies

    let projectsRoot: URL
    let launcher: GuestLauncher
    private let service: BuildService
    private let nextBuildNumber: () -> Int
    private var launchesInFlight = 0
    /// Whether `launchLastBuild()` may still launch the latest build. Reset by every build attempt.
    private var launchEligibility = LaunchEligibility()
    /// Successful builds that may still be launched by number, for callers that target one build.
    private var launchLedger = BuildLaunchLedger()
    /// When the latest build attempt started, for the launch's edit→run time.
    private var buildStart: (buildNumber: Int, at: ContinuousClock.Instant)?

    init(service: BuildService, projectsRoot: URL, launcher: GuestLauncher,
         nextBuildNumber: @escaping () -> Int = ProjectBuildModel.persistentBuildNumber) {
        self.service = service
        self.projectsRoot = projectsRoot
        self.launcher = launcher
        self.nextBuildNumber = nextBuildNumber
    }

    static func live(launcher: GuestLauncher) -> ProjectBuildModel {
        let paths = BuildPaths.live()
        return ProjectBuildModel(service: BuildService(paths: paths), projectsRoot: paths.projectsRoot,
                                 launcher: launcher)
    }

    /// Same monotonic counter the Lab uses (`guestBuildNumber`), so CFBundleVersion never repeats.
    nonisolated static func persistentBuildNumber() -> Int {
        let defaults = UserDefaults.standard
        let next = defaults.integer(forKey: "guestBuildNumber") + 1
        defaults.set(next, forKey: "guestBuildNumber")
        return next
    }

    // MARK: Intents

    /// Flush edits, build, and on success launch the guest in the embedded runtime.
    /// Returns when the build is done and the launch has settled (first scene shown, or failed), not when the guest ends.
    /// Returns nil when the call was refused up front (a build is running, or a restart is required).
    /// Pass `launch: false` to build without launching (agent builds); `launchLastBuild()` launches later.
    @discardableResult
    func build(projectID: UUID, launch shouldLaunch: Bool = true,
               onPhase: (@MainActor (BuildPhase) -> Void)? = nil) async -> BuildOutcome? {
        launchEligibility.attemptStarted() // before any early return: a refused or busy attempt orphans the old build
        guard canBuild else {
            if needsRestart { notice = BuildPipeline.relinkMessage }
            return nil
        }
        let startedAt = ContinuousClock.now
        state = .building(.frontend)
        activeProjectID = projectID
        phaseTimings = []; diagnostics = []; notice = nil; packageProgress = nil

        await flushPendingEdits?()
        let buildNumber = nextBuildNumber()
        buildStart = (buildNumber, startedAt)
        let outcome = await service.build(
            projectID: projectID, buildNumber: buildNumber,
            progress: { phase in Task { @MainActor [weak self] in self?.phaseReached(phase); onPhase?(phase) } },
            packageProgress: { step in Task { @MainActor [weak self] in self?.packageStepReached(step) } },
            log: { line in Task { @MainActor [weak self] in self?.appendLog(line) } })
        finish(outcome)
        launchEligibility.attemptFinished(succeeded: outcome.succeeded)
        if outcome.succeeded { launchLedger.recordSuccess(outcome.buildNumber) }
        guard outcome.succeeded, shouldLaunch, launchesAfterBuild else { return outcome }
        return await withLaunchPhase(outcome)
    }

    /// Launches the latest build if it succeeded and no launch has run for it yet.
    func launchLastBuild() async {
        guard !isBuilding, launchEligibility.isEligible, let outcome = lastOutcome, outcome.succeeded,
              launchesAfterBuild else { return }
        _ = await withLaunchPhase(outcome)
    }

    /// Launches exactly `outcome`, a successful build this caller made earlier, even if other builds ran since.
    /// Returns false (doing nothing) if it was already launched, isn't a known success, or a build is running now.
    func launch(build outcome: BuildOutcome) async -> Bool {
        guard !isBuilding, launchesAfterBuild, launchLedger.isPending(outcome.buildNumber) else { return false }
        _ = await withLaunchPhase(outcome)
        return true
    }

    /// Launches `outcome` for the agent's app check. The same preflight, signing and launch as `launch(build:)`, but
    /// not gated by the one-launch ledger or `launchesAfterBuild`: a check is a watched trial, and the build stays
    /// launchable afterwards unless `markLaunched` says the check left the app open.
    func launchForCheck(build outcome: BuildOutcome, runDirectory: URL, shotAtMs: Int? = nil,
                        agentCheck: GuestAgentCheck? = nil) async -> GuestLaunchRecord? {
        guard !isBuilding, let guest = outcome.guest else { return nil }
        launchesInFlight += 1
        defer { launchesInFlight -= 1 }
        let record = await launcher.launch(guest: guest, projectID: outcome.projectID, runDirectory: runDirectory,
                                           editStartedAt: nil, shotAtMs: shotAtMs, agentCheck: agentCheck)
        appendLog("check launch: \(record.outcome.rawValue)\(record.detail.map { " (\($0))" } ?? "")")
        return record
    }

    /// A one-off launch of a build nothing else owns (the framework probe): `launchForCheck`, then marks the build launched,
    /// so a later `launchLastBuild()` (an agent request that ends without building) can't launch it again.
    func launchOnce(build outcome: BuildOutcome, runDirectory: URL) async -> GuestLaunchRecord? {
        let record = await launchForCheck(build: outcome, runDirectory: runDirectory)
        markLaunched(build: outcome)
        return record
    }

    /// Records that `outcome` is running and must not be launched again (a check left the app open).
    func markLaunched(build outcome: BuildOutcome) {
        _ = launchLedger.consume(outcome.buildNumber)
        if lastOutcome?.buildNumber == outcome.buildNumber { launchEligibility.consumed() }
    }

    // MARK: Internals

    private func phaseReached(_ phase: BuildPhase) {
        if case .building = state { state = .building(phase) }
    }

    private func packageStepReached(_ step: PackageBuildProgress) {
        if case .building = state { packageProgress = step }
    }

    private func finish(_ outcome: BuildOutcome) {
        state = .idle
        packageProgress = nil
        guard outcome.status != .busy else { notice = outcome.message; return }
        lastOutcome = outcome
        phaseTimings = outcome.phases
        diagnostics = outcome.diagnostics
        if outcome.runIndexInProcess > 0 { buildCount += 1 }
        if outcome.status == .needsRestart { needsRestart = true }
        notice = outcome.message
    }

    /// Launches `outcome` and returns it with the `launch` phase (launch to first scene) when the guest showed one,
    /// so the build's timings and the session log count the launch.
    private func withLaunchPhase(_ outcome: BuildOutcome) async -> BuildOutcome {
        guard let ms = await launch(outcome)?.launchToFirstSceneMs else { return outcome }
        var timed = outcome
        timed.phases.append(PhaseTiming(phase: .launch, milliseconds: ms))
        if lastOutcome?.buildNumber == outcome.buildNumber {
            lastOutcome = timed
            phaseTimings = timed.phases
        }
        return timed
    }

    @discardableResult
    private func launch(_ outcome: BuildOutcome) async -> GuestLaunchRecord? {
        _ = launchLedger.consume(outcome.buildNumber)
        // The "latest build" flag belongs to the latest build only; launching an older one leaves it alone.
        if lastOutcome?.buildNumber == outcome.buildNumber { launchEligibility.consumed() }
        guard let guest = outcome.guest, let runDirectory = outcome.runDirectoryURL else { return nil }
        let editStartedAt = buildStart.flatMap { $0.buildNumber == outcome.buildNumber ? $0.at : nil }
        launchesInFlight += 1
        defer { launchesInFlight -= 1 }
        let record = await launcher.launch(guest: guest, projectID: outcome.projectID, runDirectory: runDirectory,
                                           editStartedAt: editStartedAt)
        appendLog("launch: \(record.outcome.rawValue)\(record.detail.map { " (\($0))" } ?? "")")
        return record
    }

    private func appendLog(_ line: String) {
        log += line + "\n"
    }
}
