#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-home-e2e [-home-e2e-hold <seconds>]`): the Apps home screen's launch, removal and delete
/// paths against real builds and the stub runtime, in one process, on the Apps tab (`scripts/sim-home-e2e.sh`).
///
/// Script: build B then A through Build & Run; launch A and then B from home (the real `AppsHomeModel`), which must
/// replace A and put B's tile first; run the preflight/sign failures through both launch paths and compare; hold a
/// launch of B half way and try to delete it (refused, bundle untouched), then let it finish and remove it; delete A
/// the way the project list does. Writes `Documents/home-e2e/home-e2e.json`, `shot-switched` / `shot-final` markers
/// and finally `DONE`.
@MainActor
final class HomeE2EScenario: ScriptedScenario {
    static let flag = "-home-e2e"
    static let holdFlag = "-home-e2e-hold"
    static let projectNames = ["A": "Home E2E A", "B": "Home E2E B"]

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let device: String
        let osVersion: String
        let observations: HomeE2EObservations
    }

    let openProjectID: UUID? = nil
    var initialTab: RootTab? { .apps }

    private let store: ProjectStore
    private let documents: URL
    private let output: URL
    private let hold: Duration
    private let build: ProjectBuildModel
    private let installer: GuestInstaller
    private let home: AppsHomeModel
    private var didRun = false

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> HomeE2EScenario? {
        guard args.contains(flag) else { return nil }
        let hold = args.firstIndex(of: holdFlag).flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil } ?? 0
        return HomeE2EScenario(store: store, documents: documents, hold: .seconds(hold), build: model)
    }

    private init(store: ProjectStore, documents: URL, hold: Duration, build: ProjectBuildModel) {
        self.store = store
        self.documents = documents
        self.output = documents.appendingPathComponent("home-e2e")
        self.hold = hold
        self.build = build
        installer = GuestInstaller(root: documents)
        home = AppsHomeModel(store: store, installRoot: documents, launcher: build.launcher)
        try? FileManager.default.removeItem(at: output)
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    }

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    func driveHome(launcher: GuestLauncher, reload: @escaping @MainActor () -> Void) async {
        guard !didRun else { return }
        didRun = true
        // The launch's cover takes the Apps tab off screen, which cancels the caller's task; a cancelled task's
        // sleeps return at once. Run unstructured.
        await Task { await run(reload: reload) }.value
    }

    // MARK: Script

    private func run(reload: @escaping @MainActor () -> Void) async {
        try? await Task.sleep(for: UIDemo.settle)
        guard let stub = build.launcher.runtime as? StubGuestRuntime else {
            return finish(setupError: "the stub runtime isn't installed", observations: nil)
        }
        do {
            let projects = try makeProjects()
            let (a, b) = (projects.a, projects.b)
            // Built B first, then A, so the builds alone leave A the most recent: only the home launches below can
            // put B's tile first.
            let builtB = await buildAndLaunch(b)
            let builtA = await buildAndLaunch(a)
            guard let packageA = builtA.package, let packageB = builtB.package else {
                return finish(setupError: "a project produced no guest package", observations: nil)
            }

            let switched = await switchApps(a: a, b: b, stub: stub)
            reload()
            await mark("shot-switched")

            let parity = await parityCases(project: a, package: packageA, stub: stub)
            let whileExiting = await launchWhileRemovalWaitsForExit(b, package: packageB, stub: stub)
            let deleteDuringLaunch = await deleteBDuringItsLaunch(b, package: packageB, stub: stub)
            let removeApp = deleteDuringLaunch.removal
            let deleted = await deleteLikeTheProjectList(a)
            reload()

            let observations = HomeE2EObservations(
                setupError: nil, buildsLaunched: builtA.launched && builtB.launched, switchedLaunch: switched.launch,
                replacedOutcome: switched.replacedOutcome, liveGuestsAfterSwitch: switched.liveGuests,
                catalogOrder: switched.order, removeApp: removeApp, deleteProject: deleted.removal, parity: parity.cases,
                deleteDuringLaunch: deleteDuringLaunch.observed, deleteWhileExiting: whileExiting,
                projectGoneAfterDelete: deleted.projectGone, preLaunchLogHasPreflightLine: parity.preflightLogged)
            await mark("shot-final")
            finish(setupError: nil, observations: observations)
        } catch {
            finish(setupError: "\(error)", observations: nil)
        }
    }

    // MARK: Setup and builds

    private func makeProjects() throws -> (a: Project, b: Project) {
        for stale in store.list().projects where Self.projectNames.values.contains(stale.name) {
            _ = try? installer.uninstall(bundleId: stale.bundleID)
            try? store.delete(stale.id)
        }
        return (try store.create(name: Self.projectNames["A"]!), try store.create(name: Self.projectNames["B"]!))
    }

    private struct Built {
        let package: GuestPackage?
        /// Packaged a guest and the launch recorded its first scene.
        let launched: Bool
    }

    /// Build & Run for one project; then Back, so the Apps tab is on screen for the next step.
    private func buildAndLaunch(_ project: Project) async -> Built {
        await build.build(projectID: project.id)
        let outcome = build.lastOutcome
        let launched = outcome?.guest != nil
            && LaunchProbe.launchOutcome(runDirectory: outcome?.runDirectory) == "launched"
        build.launcher.back()
        await waitForCover(visible: false)
        return Built(package: outcome?.guest, launched: launched)
    }

    // MARK: Switching apps from home

    private struct Switched {
        let launch: HomeE2EObservations.HomeLaunch
        let replacedOutcome: String?
        let liveGuests: Int
        let order: [String]
    }

    /// A from home (while Build & Run's A is still running), then B through the home model's own `open`.
    private func switchApps(a: Project, b: Project, stub: StubGuestRuntime) async -> Switched {
        let launcher = build.launcher
        await launcher.launchInstalled(bundleId: a.bundleID, projectID: a.id)
        await waitUntil { launcher.isCoverOnScreen }
        launcher.back()
        await waitForCover(visible: false)

        home.reload()
        if let tile = home.apps.first(where: { $0.id == b.id }) { await home.open(tile) }
        await waitUntil { launcher.isCoverOnScreen }
        launcher.back()
        await waitForCover(visible: false)
        await waitUntil { stub.liveGuestNumbers.count == 1 }

        home.reload()
        let order = home.apps.compactMap { app in Self.projectNames.first { $0.value == app.project.name }?.key }
        let bRun = latestHomeRun(for: b)
        let replaced = await settledOutcome(of: latestHomeRun(for: a), expecting: "replaced")
        return Switched(launch: homeLaunch(bRun), replacedOutcome: replaced, liveGuests: stub.liveGuestNumbers.count,
                        order: order)
    }

    // MARK: Parity

    private struct Parity {
        let cases: [HomeE2EObservations.ParityCase]
        let preflightLogged: Bool
    }

    /// The same failing condition through Build & Run's launch and the home launch; both must give the same outcome.
    private func parityCases(project: Project, package: GuestPackage, stub: StubGuestRuntime) async -> Parity {
        let launcher = build.launcher
        let signRejected = GuestSignOutcome(error: nil, signMilliseconds: 0, signatureValid: false, verifyMilliseconds: 0)
        let setups: [(String, (StubGuestRuntime) -> Void)] = [
            ("certificateMissing", { $0.requiresCertificate = true }),
            ("extensionMissing", { $0.extensionBundleId = nil }),
            ("signatureRejected", { $0.signOutcome = signRejected }),
        ]
        var cases: [HomeE2EObservations.ParityCase] = []
        var preflightLogged = false
        for (expected, apply) in setups {
            let saved = (stub.requiresCertificate, stub.extensionBundleId, stub.signOutcome)
            apply(stub)
            let buildRecord = await launcher.launch(
                guest: package, projectID: project.id,
                runDirectory: output.appendingPathComponent("parity-\(expected)-build"), editStartedAt: nil)
            let homeRecord = await launcher.launchInstalled(bundleId: project.bundleID, projectID: project.id)
            (stub.requiresCertificate, stub.extensionBundleId, stub.signOutcome) = saved
            cases.append(.init(name: expected, expected: expected, build: buildRecord.outcome.rawValue,
                               home: homeRecord.outcome.rawValue))
            if expected == "certificateMissing" { preflightLogged = homeLog(for: project).contains("preflight: certificateMissing") }
        }
        return Parity(cases: cases, preflightLogged: preflightLogged)
    }

    // MARK: Launch during a removal's exit wait

    /// Puts the project's installed app in place and running through Build & Run's install, then Back.
    private func reinstallAndRun(_ project: Project, package: GuestPackage, tag: String) async {
        let launcher = build.launcher
        await launcher.launch(guest: package, projectID: project.id,
                              runDirectory: output.appendingPathComponent("setup-\(tag)"), editStartedAt: nil)
        await waitUntil { launcher.isCoverOnScreen }
        launcher.back()
        await waitForCover(visible: false)
    }

    /// The race the launcher's removal claim exists for: B is running and slow to exit; its removal starts waiting
    /// for the exit; a launch of B arrives during that wait. Either the launch must fail as "being deleted" or the
    /// removal must be refused, and a guest must never run from a bundle that was deleted.
    private func launchWhileRemovalWaitsForExit(_ project: Project, package: GuestPackage,
                                                stub: StubGuestRuntime) async -> HomeE2EObservations.DeleteWhileExiting {
        let launcher = build.launcher
        await reinstallAndRun(project, package: package, tag: "exit-wait")
        stub.holdsExits = true
        let removing = Task { () -> Bool in
            do { _ = try await launcher.removeInstalled(bundleId: project.bundleID, projectID: project.id) }
            catch GuestLauncher.RemoveError.launchInProgress { return true }
            catch {}
            return false
        }
        await waitUntil { !stub.heldExitNumbers.isEmpty }
        let record = await launcher.launchInstalled(bundleId: project.bundleID, projectID: project.id)
        let refused = await removing.value
        stub.holdsExits = false
        if launcher.isShowingGuest {
            await waitUntil { launcher.isCoverOnScreen }
            launcher.back()
            await waitForCover(visible: false)
        }
        let intact = (try? installer.installed(bundleId: project.bundleID)) != nil
        return .init(launchOutcome: record.outcome.rawValue,
                     launchFailedAsBeingDeleted: record.outcome == .launchFailed
                         && record.detail == GuestLauncher.beingDeletedMessage,
                     removalRefused: refused, bundleIntact: intact, liveGuestsAfter: stub.liveGuestNumbers.count)
    }

    // MARK: Delete during a launch

    private struct DeleteDuring {
        let observed: HomeE2EObservations.DeleteDuringLaunch
        let removal: HomeE2EObservations.Removal
    }

    /// Holds B's launch half way (the stub's start doesn't happen), tries to remove B, lets the launch finish, then
    /// removes B through the home model while its guest is running.
    private func deleteBDuringItsLaunch(_ project: Project, package: GuestPackage,
                                        stub: StubGuestRuntime) async -> DeleteDuring {
        let launcher = build.launcher
        // The step before may have removed B (that is the expected outcome there).
        await reinstallAndRun(project, package: package, tag: "held-launch")
        let appURL = (try? installer.installed(bundleId: project.bundleID).guest.appURL)
        stub.holdsStarts = true
        let launching = Task { await launcher.launchInstalled(bundleId: project.bundleID, projectID: project.id) }
        await waitUntil { !stub.heldStartNumbers.isEmpty }

        var refused = false
        do {
            _ = try await launcher.removeInstalled(bundleId: project.bundleID, projectID: project.id)
        } catch GuestLauncher.RemoveError.launchInProgress {
            refused = true
        } catch {}
        let intact = appURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        // The project list's delete during the same launch: refused, and the project must still be there to retry.
        try? await ProjectDeletion.delete(projectID: project.id, store: store, launcher: launcher)
        let kept = store.list().projects.contains { $0.id == project.id }

        stub.holdsStarts = false
        for number in stub.heldStartNumbers { stub.releaseStart(of: number) }
        let record = await launching.value
        await waitUntil { launcher.isCoverOnScreen }
        launcher.back()
        await waitForCover(visible: false)

        let removal = await removeThroughHome(project)
        let observed = HomeE2EObservations.DeleteDuringLaunch(
            refusedWithLaunchInProgress: refused, bundleIntactWhileHeld: intact,
            launchCompleted: record.outcome == .launched, removedAfterRelease: removal.tileGone && removal.bundleGone,
            projectKeptWhenRefused: kept)
        return DeleteDuring(observed: observed, removal: removal)
    }

    /// The Apps tab's remove: the tile, the bundle and the data container must all be gone.
    private func removeThroughHome(_ project: Project) async -> HomeE2EObservations.Removal {
        let installed = try? installer.installed(bundleId: project.bundleID)
        let dataURL = installed.map { dataFolder($0.guest) }
        let before = existence(appURL: installed?.guest.appURL, dataURL: dataURL)
        home.reload()
        if let tile = home.apps.first(where: { $0.id == project.id }) { await home.remove(tile) }
        return removal(of: project, appURL: installed?.guest.appURL, dataURL: dataURL, before: before)
    }

    /// Project list delete (`ProjectDeletion`, the list's own code path): the install goes first, then the project.
    private func deleteLikeTheProjectList(_ project: Project) async -> (removal: HomeE2EObservations.Removal, projectGone: Bool) {
        let installed = try? installer.installed(bundleId: project.bundleID)
        let dataURL = installed.map { dataFolder($0.guest) }
        let before = existence(appURL: installed?.guest.appURL, dataURL: dataURL)
        try? await ProjectDeletion.delete(projectID: project.id, store: store, launcher: build.launcher)
        home.reload()
        let gone = !store.list().projects.contains { $0.id == project.id }
        return (removal(of: project, appURL: installed?.guest.appURL, dataURL: dataURL, before: before), gone)
    }

    private func existence(appURL: URL?, dataURL: URL?) -> (bundle: Bool, data: Bool) {
        let exists = { (url: URL?) in url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
        return (exists(appURL), exists(dataURL))
    }

    private func removal(of project: Project, appURL: URL?, dataURL: URL?,
                         before: (bundle: Bool, data: Bool)) -> HomeE2EObservations.Removal {
        let now = existence(appURL: appURL, dataURL: dataURL)
        return .init(bundleExistedBefore: before.bundle, dataExistedBefore: before.data,
                     tileGone: !home.apps.contains { $0.id == project.id }, bundleGone: !now.bundle, dataGone: !now.data)
    }

    private func dataFolder(_ guest: InstalledGuest) -> URL {
        documents.appendingPathComponent("Data/Application/\(guest.dataUUID)", isDirectory: true)
    }

    // MARK: Run folders

    /// The newest home run folder for the project's installed executable (`runs/<stamp>-<executable>-home`).
    private func latestHomeRun(for project: Project) -> URL? {
        guard let executable = try? installer.installed(bundleId: project.bundleID).executable else { return nil }
        let runs = documents.appendingPathComponent("runs", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? []
        return names.filter { $0.hasSuffix("-\(executable)-home") }.sorted().last
            .map { runs.appendingPathComponent($0, isDirectory: true) }
    }

    private func resultObject(_ run: URL?) -> [String: Any]? {
        run.flatMap { try? Data(contentsOf: $0.appendingPathComponent("result.json")) }
            .flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }

    private func homeLaunch(_ run: URL?) -> HomeE2EObservations.HomeLaunch {
        let object = resultObject(run)
        let launch = object?["launch"] as? [String: Any]
        let buildSections = ["build", "stages", "outcome"]
        return .init(outcome: launch?["outcome"] as? String ?? "none", source: launch?["source"] as? String ?? "none",
                     tapToFirstSceneMs: launch?["tapToFirstSceneMs"] as? Double,
                     hasBuildSection: buildSections.contains { object?[$0] != nil })
    }

    private func homeLog(for project: Project) -> String {
        latestHomeRun(for: project)
            .flatMap { try? String(contentsOf: $0.appendingPathComponent("log.txt"), encoding: .utf8) } ?? ""
    }

    /// The run's recorded outcome, once it is the expected one (a replaced guest's record is written when it exits).
    private func settledOutcome(of run: URL?, expecting expected: String) async -> String? {
        let current = { LaunchProbe.launchOutcome(runDirectory: run?.path) }
        await waitUntil { current() == expected }
        return current()
    }

    // MARK: Waiting and recording

    private func waitUntil(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func waitForCover(visible: Bool) async {
        await waitUntil { build.launcher.isCoverOnScreen == visible }
        try? await Task.sleep(for: UIDemo.settle)
    }

    private func finish(setupError: String?, observations: HomeE2EObservations?) {
        let result = observations ?? HomeE2EObservations(
            setupError: setupError, buildsLaunched: false,
            switchedLaunch: .init(outcome: "none", source: "none", tapToFirstSceneMs: nil, hasBuildSection: false),
            replacedOutcome: nil, liveGuestsAfterSwitch: 0, catalogOrder: [],
            removeApp: .init(bundleExistedBefore: false, dataExistedBefore: false, tileGone: false, bundleGone: false,
                             dataGone: false),
            deleteProject: .init(bundleExistedBefore: false, dataExistedBefore: false, tileGone: false, bundleGone: false,
                                 dataGone: false), parity: [],
            deleteDuringLaunch: .init(refusedWithLaunchInProgress: false, bundleIntactWhileHeld: false,
                                      launchCompleted: false, removedAfterRelease: false,
                                      projectKeptWhenRefused: false),
            deleteWhileExiting: .init(launchOutcome: "none", launchFailedAsBeingDeleted: false, removalRefused: false,
                                      bundleIntact: false, liveGuestsAfter: 0),
            projectGoneAfterDelete: false,
            preLaunchLogHasPreflightLine: false)
        let verdict = HomeE2EVerdict.evaluate(result)
        let encoded = Result(pass: verdict.pass, reasons: verdict.reasons, device: UIDevice.current.model,
                             osVersion: ProcessInfo.processInfo.operatingSystemVersionString, observations: result)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(encoded) { try? data.write(to: output.appendingPathComponent("home-e2e.json")) }
        try? build.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }

    /// Drops a marker file, then holds so the script can capture the screen.
    private func mark(_ name: String) async {
        FileManager.default.createFile(atPath: output.appendingPathComponent(name).path, contents: Data())
        try? await Task.sleep(for: hold)
    }
}
#endif
