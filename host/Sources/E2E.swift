#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-e2e [-e2e-hold <seconds>]`): the whole edit→run loop in one process,
/// driven through `ProjectEditorModel` and the real `ProjectBuildModel`, the same APIs the UI uses,
/// on a live project screen so `scripts/sim-e2e.sh` can screenshot it.
///
/// Script: create "E2E Demo" and build; break `ContentView.swift` and build (expect one mapped
/// error, no guest, no launch); fix and build; edit a `Text` and build 5 times. Writes
/// `Documents/e2e/e2e.json` plus `shot-guest` / `shot-error` / `shot-crash` / `shot-final` markers (held for `-e2e-hold`
/// seconds so the script can capture the screen) and finally `DONE`.
@MainActor
final class E2EScenario: ScriptedScenario {
    static let flag = "-e2e"
    static let holdFlag = "-e2e-hold"
    static let projectName = "E2E Demo"
    static let editCount = 5
    static let brokenLine = "let e2eBroken: Int = \"s\""

    struct Record: Codable {
        let name: String
        let status: String
        let succeeded: Bool
        let diagnostics: [Diagnostic]
        let phases: [PhaseTiming]
        let hasGuest: Bool
        let footprintBeforeBytes: UInt64?
        let footprintAfterBytes: UInt64?
        let launchStatus: String
        /// `launch.outcome` in the build's result.json when the build returned.
        let launchOutcome: String?
        let runDirectory: String?
    }

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let device: String
        let osVersion: String
        let buildsInProcess: Int
        let builds: [Record]
        let launchCount: Int
        let crash: E2ECrash?
        let sheet: E2ESheetLaunch
        let rebuild: E2ERebuildRace?
        let recovery: E2ECoverRecovery
    }

    let openProjectID: UUID?
    private let project: Project?
    private let setupError: String?
    private let output: URL
    private let hold: Duration
    private let build: ProjectBuildModel
    private let probe: LaunchProbe
    private var didRun = false

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> E2EScenario? {
        guard args.contains(flag) else { return nil }
        let hold = args.firstIndex(of: holdFlag).flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil } ?? 0
        return E2EScenario(store: store, output: documents.appendingPathComponent("e2e"), hold: .seconds(hold), build: model)
    }

    private init(store: ProjectStore, output: URL, hold: Duration, build: ProjectBuildModel) {
        self.output = output
        self.hold = hold
        self.build = build
        // The editor is mounted, so its real guest cover presents; the probe only records.
        probe = LaunchProbe(launcher: build.launcher, presents: false)
        let fm = FileManager.default
        try? fm.removeItem(at: output)
        try? fm.createDirectory(at: output, withIntermediateDirectories: true)
        for stale in store.list().projects where stale.name == Self.projectName { try? store.delete(stale.id) }
        do {
            let created = try store.create(name: Self.projectName)
            project = created
            openProjectID = created.id
            setupError = nil
        } catch {
            project = nil
            openProjectID = nil
            setupError = "\(error)"
        }
    }

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {
        guard !didRun else { return }
        didRun = true
        // The caller's task is cancelled when its view goes away (a sheet opening, the guest cover), and a cancelled
        // task's sleeps return at once: every settle and hold below would silently become a no-op. Run unstructured.
        await Task { await run(model, showStatus: showStatus) }.value
    }

    private func run(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {
        try? await Task.sleep(for: UIDemo.settle)
        var records: [Record] = []
        var expectedLine = 0

        /// A launched build shows the guest over the editor. `shot` holds for a capture of it; then Back, so the
        /// editor is visible for the next step.
        func buildStep(_ name: String, shot: String? = nil) async {
            await model.build()
            records.append(record(name, model))
            if let shot {
                try? await Task.sleep(for: UIDemo.settle)
                await mark(shot)
            }
            build.launcher.back()
            try? await Task.sleep(for: UIDemo.settle)
        }

        model.select("ContentView.swift")
        let original = model.selectedText
        await buildStep("template", shot: "shot-guest")

        let broken = original + "\n" + Self.brokenLine + "\n"
        expectedLine = (broken.components(separatedBy: "\n").firstIndex { $0.contains("e2eBroken") } ?? -1) + 1
        model.textChanged(broken, in: "ContentView.swift")
        await buildStep("broken")
        if let error = model.diagnostics.first(where: { $0.severity == .error }) { model.open(error) }
        try? await Task.sleep(for: UIDemo.settle)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        await mark("shot-error")

        model.textChanged(original, in: "ContentView.swift")
        await buildStep("fixed")
        for n in 1...Self.editCount {
            model.textChanged(original.replacingOccurrences(of: "Hello, world!", with: "E2E edit \(n)"), in: "ContentView.swift")
            await buildStep("edit\(n)")
        }

        // Kill the guest from outside: the editor must record a crash and still build.
        let crash = crashGuest()
        try? await Task.sleep(for: UIDemo.settle)
        await mark("shot-crash")
        model.textChanged(original.replacingOccurrences(of: "Hello, world!", with: "E2E after crash"), in: "ContentView.swift")
        await buildStep(E2EVerdict.afterCrashName)

        // A launch while a child sheet (Status) is open: the guest must still reach the screen, and Show app must
        // bring it back after Back. Both are read from the cover view's own appear/disappear, not launcher state.
        showStatus()
        try? await Task.sleep(for: UIDemo.settle)
        model.textChanged(original.replacingOccurrences(of: "Hello, world!", with: "E2E sheet open"), in: "ContentView.swift")
        await model.build()
        records.append(record(E2EVerdict.withSheetName, model))
        try? await Task.sleep(for: UIDemo.settle)
        let onScreenAfterLaunch = build.launcher.isCoverOnScreen
        build.launcher.back()
        await waitForCover(visible: false)
        build.launcher.show()
        await waitForCover(visible: true)
        let onScreenAfterShow = build.launcher.isCoverOnScreen
        build.launcher.back()
        await waitForCover(visible: false)
        dismissTopSheet()
        try? await Task.sleep(for: UIDemo.settle)
        let sheet = E2ESheetLaunch(coverOnScreenAfterLaunch: onScreenAfterLaunch, coverOnScreenAfterShowApp: onScreenAfterShow)

        let recovery = await coverRecovery(model, original: original, showStatus: showStatus)
        let race = await rebuildBeforeStart(model, original: original)

        write(records, expectedLine: expectedLine, crash: crash, sheet: sheet, race: race, recovery: recovery)
        await mark("shot-final")
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }

    // MARK: Cover recovery

    /// How long an alert sits on top through a launch: longer than any retry cap the presenter ever had.
    static let alertHold: Duration = .seconds(8)

    /// (1) A confirmation alert is up when the agent's final build launches and stays for `alertHold`; once it
    /// is dismissed, Back then Show app must put the guest on screen. (2) The sheet the cover was presented from
    /// is dismissed by code (UIKit takes the cover down with it); Back then Show app must still work.
    private func coverRecovery(_ model: ProjectEditorModel, original: String,
                               showStatus: @escaping () -> Void) async -> E2ECoverRecovery {
        guard let projectID = openProjectID else { return E2ECoverRecovery(coverOnScreenAfterLongAlert: false, coverOnScreenAfterSheetDismissed: false) }
        let launcher = build.launcher

        let alert = UIAlertController(title: "E2E confirmation", message: "Held while a build launches.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        // The alert must really be up before the launch starts (a present issued mid-transition is dropped, and then
        // the dismissal below would do nothing).
        await waitUntil {
            if alert.presentingViewController == nil {
                GuestCoverPresenter.topViewController().map { $0.present(alert, animated: false) }
            }
            return alert.presentingViewController != nil && alert.viewIfLoaded?.window != nil
        }
        model.textChanged(original.replacingOccurrences(of: "Hello, world!", with: "E2E alert held"), in: "ContentView.swift")
        let launching = Task { await build.build(projectID: projectID) }
        // Hold the alert from the moment the launch wants the guest on screen, not from the build's start.
                await waitUntil { launcher.isShowingGuest }
                try? await Task.sleep(for: Self.alertHold)
        alert.presentingViewController?.dismiss(animated: false)
        _ = await launching.value
        await waitUntil { launcher.isCoverOnScreen }
        launcher.back()
        await waitForCover(visible: false)
        launcher.show()
        await waitForCover(visible: true)
        let afterAlert = launcher.isCoverOnScreen
        launcher.back()
        await waitForCover(visible: false)

        showStatus()
        try? await Task.sleep(for: UIDemo.settle)
        model.textChanged(original.replacingOccurrences(of: "Hello, world!", with: "E2E host sheet dismissed"), in: "ContentView.swift")
        await model.build()
        await waitUntil { launcher.isCoverOnScreen }
        // Dismiss the sheet under the cover: UIKit takes the cover down with it, without anyone asking.
        GuestCoverPresenter.topViewController()?.presentingViewController?.presentingViewController?.dismiss(animated: false)
        // No Back first: the launcher still wants the guest shown, so Show app must get it on screen again.
        try? await Task.sleep(for: UIDemo.settle)
        launcher.show()
        await waitForCover(visible: true)
        let afterDismissal = launcher.isCoverOnScreen
        launcher.back()
        await waitForCover(visible: false)
        dismissTopSheet()
        try? await Task.sleep(for: UIDemo.settle)
        return E2ECoverRecovery(coverOnScreenAfterLongAlert: afterAlert, coverOnScreenAfterSheetDismissed: afterDismissal)
    }

    // MARK: Rebuild before the first guest started

    /// Rebuild while the first guest is still starting (Rebuild during install/sign, or after a first-scene
    /// timeout): the second launch replaces it, and then the first guest's process starts after all. The device
    /// runtime can't kill a guest that hasn't started, so the host must terminate that guest itself when its start
    /// arrives; otherwise a process runs with no owner. Ground truth is the stub's own process table.
    private func rebuildBeforeStart(_ model: ProjectEditorModel, original: String) async -> E2ERebuildRace? {
        guard let stub = build.launcher.runtime as? StubGuestRuntime, let projectID = openProjectID else { return nil }
        // Straight through the build model: the editor model refuses a second build while the first one's launch
        // is still settling, but Rebuild from the capsule goes through the build model.
        let first = stub.launches + 1
        stub.holdsStarts = true
        model.textChanged(original.replacingOccurrences(of: "Hello, world!", with: "E2E rebuild race 1"), in: "ContentView.swift")
        let firstBuild = Task { await build.build(projectID: projectID) }
        await waitUntil { stub.heldStartNumbers.contains(first) }
        stub.holdsStarts = false
        model.textChanged(original.replacingOccurrences(of: "Hello, world!", with: "E2E rebuild race 2"), in: "ContentView.swift")
        await build.build(projectID: projectID)
        _ = await firstBuild.value
        stub.releaseStart(of: first)
        try? await Task.sleep(for: UIDemo.settle)
        build.launcher.back()
        await waitForCover(visible: false)
        let live = stub.liveGuestNumbers
        return E2ERebuildRace(liveGuestsAfterLateStart: live.count, newestGuestAlive: live.contains(stub.launches))
    }

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    // MARK: Recording

    /// Waits (up to a few seconds) for the cover view to report appearing or disappearing.
    private func waitForCover(visible: Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while build.launcher.isCoverOnScreen != visible, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        try? await Task.sleep(for: UIDemo.settle)
    }

    /// Dismisses the sheet the scenario opened (Status), whatever SwiftUI state backs it.
    private func dismissTopSheet() {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        var top = scene?.windows.first { $0.isKeyWindow }?.rootViewController
        while let next = top?.presentedViewController, next.presentedViewController != nil { top = next }
        top?.presentedViewController?.dismiss(animated: false)
    }

    /// The stub guest dies on its own; the launcher must record it as a crash and keep exit info.
    private func crashGuest() -> E2ECrash? {
        guard let stub = build.launcher.runtime as? StubGuestRuntime else { return nil }
        stub.simulateCrash()
        return E2ECrash(recordedOutcome: build.launcher.lastRecord?.outcome.rawValue,
                        hasLastExit: build.launcher.lastExit != nil)
    }

    private func record(_ name: String, _ model: ProjectEditorModel) -> Record {
        let outcome = build.lastOutcome
        let report = model.lastReport
        return Record(name: name, status: outcome?.status.rawValue ?? "none", succeeded: report?.succeeded ?? false,
                      diagnostics: model.diagnostics, phases: build.phaseTimings, hasGuest: outcome?.guest != nil,
                      footprintBeforeBytes: report?.footprintBefore, footprintAfterBytes: report?.footprintAfter,
                      launchStatus: "\(build.launchStatus)",
                      launchOutcome: LaunchProbe.launchOutcome(runDirectory: outcome?.runDirectory),
                      runDirectory: outcome?.runDirectory)
    }

    private func write(_ records: [Record], expectedLine: Int, crash: E2ECrash?, sheet: E2ESheetLaunch,
                       race: E2ERebuildRace?, recovery: E2ECoverRecovery) {
        let inputs = records.map { record in
            let error = record.diagnostics.first { $0.severity == .error }
            return E2EBuild(name: record.name, succeeded: record.succeeded,
                            errorCount: record.diagnostics.filter { $0.severity == .error }.count,
                            firstErrorFile: error?.file, firstErrorLine: error?.line, hasGuest: record.hasGuest,
                            launched: record.launchOutcome == "launched", footprintAfterBytes: record.footprintAfterBytes)
        }
        var verdict = E2EVerdict.evaluate(inputs, crash: crash, sheet: sheet, rebuildRace: race, coverRecovery: recovery, expectedErrorFile: "ContentView.swift",
                                          expectedErrorLine: expectedLine)
        if let setupError { verdict.reasons.append("setup failed: \(setupError)"); verdict.pass = false }
        let result = Result(pass: verdict.pass, reasons: verdict.reasons, device: UIDevice.current.model,
                            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                            buildsInProcess: build.buildCount, builds: records, launchCount: probe.launchCount,
                            crash: crash, sheet: sheet, rebuild: race, recovery: recovery)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("e2e.json")) }
        try? build.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
    }

    /// Drops a marker file, then holds so the script can capture the screen.
    private func mark(_ name: String) async {
        FileManager.default.createFile(atPath: output.appendingPathComponent(name).path, contents: Data())
        try? await Task.sleep(for: hold)
    }
}
#endif
