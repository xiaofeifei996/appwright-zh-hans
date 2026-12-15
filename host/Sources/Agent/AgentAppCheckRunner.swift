import EditRunKit
import Foundation

/// The host side of the agent's `run` tool and final check: launches the request's build through the normal
/// `GuestLauncher` path, watches it for the window, and reports how it went. The cover opens over the agent sheet
/// while it runs and closes afterwards, except for a healthy final check, which leaves the app open.
///
/// The decisions are in `AgentAppCheck` (unit-tested); this is the glue to the launcher.
@MainActor
final class AgentAppCheckRunner {
    private let builds: any AgentAppLaunching
    private let launcher: GuestLauncher
    private let launchesAfterBuild: @MainActor () -> Bool
    /// The agent run's folder; each check writes its launch to `app-run-<n>` inside it.
    private let runFolder: @MainActor () -> URL?
    private let screenshots: any ScreenshotProcessing
    /// One poll interval of the grace wait for the guest's screenshot; injected so a test needn't sleep.
    private let sleep: @Sendable (Duration) async -> Void
    /// False once Appwright is in the background: steps stop there (the hide path) instead of running out the ~30 s
    /// background budget against a guest that may be suspended.
    private let isForeground: @MainActor () -> Bool

    init(builds: any AgentAppLaunching, launcher: GuestLauncher, launchesAfterBuild: @escaping @MainActor () -> Bool,
         runFolder: @escaping @MainActor () -> URL?, screenshots: any ScreenshotProcessing = ImageIOScreenshotProcessor(),
         sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         isForeground: @escaping @MainActor () -> Bool = { UIKitLifecycle().isForeground }) {
        self.builds = builds
        self.launcher = launcher
        self.launchesAfterBuild = launchesAfterBuild
        self.runFolder = runFolder
        self.screenshots = screenshots
        self.sleep = sleep
        self.isForeground = isForeground
    }

    /// The guest captures this long before the watch window ends, so the capture lands inside it.
    static let shotLeadMs = 500
    static func shotAtMs(seconds: Int) -> Int { max(seconds * 1000 - shotLeadMs, 0) }

    /// Runs one check. Throws `CancellationError` (after stopping the guest) when the agent's task is cancelled.
    /// The cover shows the check's banner from before the launch until the check ends, however it ends.
    func run(_ request: AgentAppRunRequest) async throws -> AgentAppRunReport {
        // A request resumed after a relaunch has no build in this process: the agent must build before it runs.
        guard builds.peekRequestBuild() != nil else { throw AgentAppRunError.noRequestBuild }
        return try await launcher.agentChecks.perform(request) { try await check(request) }
    }

    private func check(_ request: AgentAppRunRequest) async throws -> AgentAppRunReport {
        let launcher = launcher
        let report = await withTaskCancellationHandler {
            await perform(request)
        } onCancel: {
            Task { @MainActor in launcher.stop() }
        }
        if Task.isCancelled {
            _ = await launcher.stopLatestAndWait()
            throw CancellationError()
        }
        return report
    }

    private func perform(_ request: AgentAppRunRequest) async -> AgentAppRunReport {
        guard let build = builds.peekRequestBuild(), let folder = runFolder() else {
            return AgentAppRunReport(outcome: .unavailable, detail: "There is no successful build of this request to run.")
        }
        // Cancelled while waiting for the folder or the build: nothing has launched, so nothing to stop or undo.
        if Task.isCancelled { return AgentAppRunReport(outcome: .stoppedByUser) }
        let runDirectory = Self.nextRunDirectory(in: folder)
        let clock = ContinuousClock()
        let started = clock.now
        let shotAtMs = request.screenshot ? Self.shotAtMs(seconds: request.seconds) : nil
        // SwiftUI's elements exist only with application accessibility on; only a check that reads them turns it on.
        let agentCheck = GuestAgentCheck(readsElements: request.screenshot || !request.steps.isEmpty)
        guard let record = await builds.launchForCheck(build, runDirectory: runDirectory, shotAtMs: shotAtMs,
                                                       agentCheck: agentCheck) else {
            return AgentAppRunReport(outcome: .unavailable, detail: "The app couldn't be launched: a build is running.")
        }
        if Task.isCancelled { return AgentAppRunReport(outcome: .stoppedByUser) }
        guard record.outcome == .launched else {
            await launcher.awaitCapture()
            return await report(for: launcher.lastRecord ?? record, end: .exited, stoppedByCheck: false,
                                runDirectory: runDirectory, fallbackMs: started.milliseconds(to: clock.now))
        }

        let watchStarted = clock.now
        launcher.agentChecks.watchStarted()
        let watched = await launcher.watch(for: .seconds(request.seconds))
        // Read before the guest is stopped: its files are in its own container, and a stop must not race the read.
        let shot = request.screenshot ? await captureShot(end: watched, folder: folder, runDirectory: runDirectory) : nil
        // P-11: the agent's steps run once the window is over, while the app is still up and the banner still blocks
        // touches; the host adds one capture of its own for the screen after them.
        let driven = watched == .windowElapsed && !request.steps.isEmpty && !Task.isCancelled
            ? await driveSteps(request.steps, folder: folder, runDirectory: runDirectory) : nil
        let diagnostics = await readDiagnostics()
        let end = AgentStepRun.end(watch: watched, steps: driven?.ended)
        var stoppedByCheck = false
        var leftOpen = false
        switch end {
        case .windowElapsed:
            // A cancelled check is stopped by `run`, so it must not mark the build launched first.
            if !Task.isCancelled && AgentAppCheck.shouldLeaveOpen(isFinal: request.isFinal, outcome: .running,
                                                                  launchesAfterBuild: launchesAfterBuild()) {
                builds.markLaunched(build)
                leftOpen = true
            } else {
                stoppedByCheck = true
                _ = await launcher.stopLatestAndWait()
            }
        case .hidden:
            // Stop Check on the banner (the same as Back): the agent is told the user stopped it.
            _ = await launcher.stopLatestAndWait()
        case .exited:
            break
        }
        await launcher.awaitCapture()
        var result = await report(for: launcher.lastRecord ?? record, end: end, stoppedByCheck: stoppedByCheck,
                                  runDirectory: runDirectory, fallbackMs: watchStarted.milliseconds(to: clock.now))
        // A healthy window with the app left running: the record still says launched.
        if leftOpen { result.leftOpen = true }
        result.shot = shot
        result.diagnostics = diagnostics
        if let driven {
            result.steps = driven.run.steps
            result.finalTree = driven.run.finalTree
            result.shots = driven.shots
        }
        return result
    }

    private struct DrivenSteps {
        let run: AgentStepRun
        let ended: GuestStepDriver.End?
        let shots: [CapturedShot]
    }

    /// Drives `steps` plus a trailing capture in the running guest, then keeps each step's picture and element list in
    /// the run's folder as `step-<i>.{png,jpg,txt}`.
    private func driveSteps(_ steps: [AgentRunStep], folder: URL, runDirectory: URL) async -> DrivenSteps? {
        guard let captureDirectory = launcher.captureDirectory else { return nil }
        let runId = captureDirectory.lastPathComponent
        let clock = ContinuousClock()
        let origin = clock.now
        let sleep = sleep
        let driver = GuestStepDriver(captureDirectory: captureDirectory, processor: screenshots,
                                     trigger: { [launcher] _ in launcher.shotTrigger(runId) },
                                     isAlive: { [launcher] in launcher.runtime.isRunning },
                                     isHidden: { [launcher, isForeground] in !launcher.isShowingGuest || !isForeground() },
                                     tick: { await sleep(.milliseconds(GuestStepDriver.pollMs)) },
                                     now: { origin.milliseconds(to: clock.now) })
        let tracker = launcher.agentChecks
        let run = await driver.run(steps + [.shot]) { tracker.stepStarted($0, of: steps.count) }
        let relative = "\(folder.lastPathComponent)/\(runDirectory.lastPathComponent)"
        let shots = await Self.storeSteps(run.results, agentStepCount: steps.count, into: runDirectory, relativeFolder: relative)
        return DrivenSteps(run: AgentStepRun(run, agentStepCount: steps.count), ended: run.ended, shots: shots)
    }

    /// File I/O off the main actor. Writes are best effort: a picture that can't be stored isn't sent.
    private nonisolated static func storeSteps(_ results: [AgentStepResult], agentStepCount: Int, into runDirectory: URL,
                                               relativeFolder: String) async -> [CapturedShot] {
        await Task.detached(priority: .utility) { () -> [CapturedShot] in
            try? FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
            let run = runDirectory.lastPathComponent
            var shots: [CapturedShot] = []
            for (index, result) in results.enumerated() {
                let base = "step-\(index + 1)"
                if let tree = result.tree {
                    try? Data(tree.utf8).write(to: runDirectory.appendingPathComponent("\(base).txt"), options: .atomic)
                }
                guard let shot = result.shot else { continue }
                let label = AgentStepRun.shotLabel(index: index, agentStepCount: agentStepCount)
                try? shot.png.write(to: runDirectory.appendingPathComponent("\(base).png"), options: .atomic)
                guard let jpeg = shot.processed.jpeg else {
                    shots.append(CapturedShot(run: run, file: "", bytes: shot.png.count, width: 0, height: 0, blank: true,
                                              tree: result.tree, label: label))
                    continue
                }
                let name = "\(base).jpg"
                guard (try? jpeg.data.write(to: runDirectory.appendingPathComponent(name), options: .atomic)) != nil else { continue }
                shots.append(CapturedShot(run: run, file: "\(relativeFolder)/\(name)", bytes: jpeg.data.count, width: jpeg.width,
                                          height: jpeg.height, blank: false, tree: result.tree, label: label))
            }
            return shots
        }.value
    }

    /// The guest's Logger entries, hangs and memory peak, read before the guest is stopped.
    private func readDiagnostics() async -> GuestDiagnostics? {
        guard let captureDirectory = launcher.captureDirectory else { return nil }
        return await Task.detached(priority: .utility) { GuestDiagnostics.read(captureDirectory: captureDirectory) }.value
    }

    /// The guest's screenshot, once it's there: gives a live guest a short grace to finish writing it, then copies
    /// `shot.png` and `tree.txt` into the run's folder and stores the fitted `shot.jpg` next to them.
    private func captureShot(end: GuestWatchEnd, folder: URL, runDirectory: URL) async -> CapturedShot? {
        guard let captureDirectory = launcher.captureDirectory else { return nil }
        let png = captureDirectory.appendingPathComponent(Self.shotFileName)
        if end == .windowElapsed {
            let sleep = sleep
            _ = await ShotAwaiter.wait(isAlive: { [launcher] in launcher.runtime.isRunning },
                                       hasShot: { FileManager.default.fileExists(atPath: png.path) },
                                       tick: { await sleep(.milliseconds(ShotAwaiter.pollMs)) })
        }
        let relative = "\(folder.lastPathComponent)/\(runDirectory.lastPathComponent)"
        return await Self.collectShot(from: captureDirectory, into: runDirectory, relativeFolder: relative, processor: screenshots)
    }

    static let shotFileName = "shot.png"
    private static let treeFileName = "tree.txt"
    /// The guest's tree is capped at 4 KB; a file much bigger isn't ours and is ignored.
    private static let maxTreeBytes = 16 * 1024
    /// A retina screen's PNG is a few MB; refuse a file far beyond that rather than decode it.
    private static let maxShotBytes = 25 * 1024 * 1024

    /// File I/O and image work, off the main actor. A missing, oversized or undecodable file is "no screenshot".
    private nonisolated static func collectShot(from captureDirectory: URL, into runDirectory: URL, relativeFolder: String,
                                                processor: any ScreenshotProcessing) async -> CapturedShot? {
        await Task.detached(priority: .utility) { () -> CapturedShot? in
            // The guest owns its container: read every component without following links, and only regular files.
            guard let location = GuestCaptureLocation.split(captureDirectory: captureDirectory),
                  let png = ConfinedFile.read(under: location.container, path: location.path + [shotFileName], maxBytes: maxShotBytes),
                  let processed = try? processor.process(png: png) else { return nil }
            let tree = ConfinedFile.read(under: location.container, path: location.path + [treeFileName], maxBytes: maxTreeBytes)
                .flatMap { String(data: $0, encoding: .utf8) }
            let manager = FileManager.default
            try? manager.createDirectory(at: runDirectory, withIntermediateDirectories: true)
            try? png.write(to: runDirectory.appendingPathComponent(shotFileName), options: .atomic)
            if let tree { try? Data(tree.utf8).write(to: runDirectory.appendingPathComponent(treeFileName), options: .atomic) }
            let run = runDirectory.lastPathComponent
            guard let jpeg = processed.jpeg else {
                return CapturedShot(run: run, file: "", bytes: png.count, width: 0, height: 0, blank: true, tree: tree)
            }
            let jpegName = RunsScreenshotStore.fileName
            do { try jpeg.data.write(to: runDirectory.appendingPathComponent(jpegName), options: .atomic) } catch { return nil }
            return CapturedShot(run: run, file: "\(relativeFolder)/\(jpegName)", bytes: jpeg.data.count, width: jpeg.width,
                                height: jpeg.height, blank: false, tree: tree)
        }.value
    }

    private func report(for record: GuestLaunchRecord, end: GuestWatchEnd, stoppedByCheck: Bool, runDirectory: URL,
                        fallbackMs: Int) async -> AgentAppRunReport {
        let outcome = AgentAppCheck.classify(launch: record, end: end, stopRequestedByCheck: stoppedByCheck)
        let crash = launcher.lastCrash.flatMap { $0.build == record.build ? $0.report : nil }
        let logTail: String
        if let crash { logTail = crash.logTail } else { logTail = await Self.logTail(in: runDirectory) }
        let detail: String? = switch outcome {
        case .unavailable: PipelineNoticeView.blockedText(record.outcome, record.detail)
        case .launchFailed: record.detail
        default: nil
        }
        return AgentAppRunReport(outcome: outcome, ranForMs: record.ranForMs.map(Int.init) ?? fallbackMs,
                                 crash: outcome == .crashed || outcome == .launchFailed ? crash?.summary : nil,
                                 detail: detail, logTail: logTail)
    }

    /// `app-run-<n>`, one past the checks already in the folder.
    private static func nextRunDirectory(in folder: URL) -> URL {
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let used = existing.filter { $0.hasPrefix("app-run-") }.count
        return folder.appendingPathComponent("app-run-\(used + 1)", isDirectory: true)
    }

    /// The tail of the guest's output that `GuestLauncher` copied into the run folder when the guest ended.
    private nonisolated static func logTail(in runDirectory: URL) async -> String {
        await Task.detached(priority: .utility) {
            let data = try? Data(contentsOf: runDirectory.appendingPathComponent("guest-output.txt"))
            return GuestLogTail.tail(data ?? Data())
        }.value
    }
}

private extension ContinuousClock.Instant {
    func milliseconds(to end: ContinuousClock.Instant) -> Int {
        let parts = duration(to: end).components
        return Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
    }
}
