import Foundation

/// What the `-home-e2e` scenario observed. Outcomes are `GuestLaunchRecord.Outcome` raw values, `source` a
/// `GuestLaunchRecord.Source` raw value; the scenario reads them back from the run folders it caused.
public struct HomeE2EObservations: Codable, Equatable, Sendable {
    /// A launch from the Apps home screen: what its record says.
    public struct HomeLaunch: Codable, Equatable, Sendable {
        public var outcome: String
        public var source: String
        public var tapToFirstSceneMs: Double?
        /// The run's `result.json` has a `build` section. A home run has none.
        public var hasBuildSection: Bool

        public init(outcome: String, source: String, tapToFirstSceneMs: Double?, hasBuildSection: Bool) {
            self.outcome = outcome
            self.source = source
            self.tapToFirstSceneMs = tapToFirstSceneMs
            self.hasBuildSection = hasBuildSection
        }
    }

    /// What an app's removal left behind. All three must be gone, and the bundle and data must have existed before:
    /// "gone" after nothing was there proves nothing.
    public struct Removal: Codable, Equatable, Sendable {
        public var bundleExistedBefore: Bool
        public var dataExistedBefore: Bool
        public var tileGone: Bool
        public var bundleGone: Bool
        public var dataGone: Bool

        public init(bundleExistedBefore: Bool, dataExistedBefore: Bool, tileGone: Bool, bundleGone: Bool, dataGone: Bool) {
            self.bundleExistedBefore = bundleExistedBefore
            self.dataExistedBefore = dataExistedBefore
            self.tileGone = tileGone
            self.bundleGone = bundleGone
            self.dataGone = dataGone
        }
    }

    /// The same failing condition driven through Build & Run and through the Apps home screen.
    public struct ParityCase: Codable, Equatable, Sendable {
        public var name: String
        public var expected: String
        public var build: String?
        public var home: String?

        public init(name: String, expected: String, build: String?, home: String?) {
            self.name = name
            self.expected = expected
            self.build = build
            self.home = home
        }
    }

    /// Deleting an app while its launch is held half way (the stub's start is held back).
    public struct DeleteDuringLaunch: Codable, Equatable, Sendable {
        public var refusedWithLaunchInProgress: Bool
        public var bundleIntactWhileHeld: Bool
        public var launchCompleted: Bool
        public var removedAfterRelease: Bool
        /// A project delete made during the launch was refused, and it left the project in place so the delete can
        /// be retried (the install goes first; the project only after it).
        public var projectKeptWhenRefused: Bool

        public init(refusedWithLaunchInProgress: Bool, bundleIntactWhileHeld: Bool, launchCompleted: Bool,
                    removedAfterRelease: Bool, projectKeptWhenRefused: Bool) {
            self.projectKeptWhenRefused = projectKeptWhenRefused
            self.refusedWithLaunchInProgress = refusedWithLaunchInProgress
            self.bundleIntactWhileHeld = bundleIntactWhileHeld
            self.launchCompleted = launchCompleted
            self.removedAfterRelease = removedAfterRelease
        }
    }

    /// A launch requested while the removal of the same app waits for its running guest to exit.
    public struct DeleteWhileExiting: Codable, Equatable, Sendable {
        public var launchOutcome: String
        /// The launch was failed with the launcher's "being deleted" message.
        public var launchFailedAsBeingDeleted: Bool
        /// The removal was refused with `launchInProgress`.
        public var removalRefused: Bool
        /// The app's bundle exists once both have settled.
        public var bundleIntact: Bool
        public var liveGuestsAfter: Int

        public init(launchOutcome: String, launchFailedAsBeingDeleted: Bool, removalRefused: Bool, bundleIntact: Bool,
                    liveGuestsAfter: Int) {
            self.launchOutcome = launchOutcome
            self.launchFailedAsBeingDeleted = launchFailedAsBeingDeleted
            self.removalRefused = removalRefused
            self.bundleIntact = bundleIntact
            self.liveGuestsAfter = liveGuestsAfter
        }
    }

    public var setupError: String?
    /// Both projects built, packaged a guest and launched through Build & Run.
    public var buildsLaunched: Bool
    /// The second app, launched from home while the first was running.
    public var switchedLaunch: HomeLaunch
    /// The first app's record once the second took over.
    public var replacedOutcome: String?
    public var liveGuestsAfterSwitch: Int
    /// Tile order by project name, as the Apps tab lists them.
    public var catalogOrder: [String]
    public var removeApp: Removal
    /// Deleting a project the way the project list does: the install goes with it.
    public var deleteProject: Removal
    public var parity: [ParityCase]
    public var deleteDuringLaunch: DeleteDuringLaunch
    public var deleteWhileExiting: DeleteWhileExiting
    /// The project is gone from the store after a delete that succeeded.
    public var projectGoneAfterDelete: Bool
    /// A launch that fails preflight still keeps what it logged before it had a record to write to.
    public var preLaunchLogHasPreflightLine: Bool

    public init(setupError: String?, buildsLaunched: Bool, switchedLaunch: HomeLaunch, replacedOutcome: String?,
                liveGuestsAfterSwitch: Int, catalogOrder: [String], removeApp: Removal, deleteProject: Removal,
                parity: [ParityCase], deleteDuringLaunch: DeleteDuringLaunch, deleteWhileExiting: DeleteWhileExiting,
                projectGoneAfterDelete: Bool, preLaunchLogHasPreflightLine: Bool) {
        self.projectGoneAfterDelete = projectGoneAfterDelete
        self.setupError = setupError
        self.buildsLaunched = buildsLaunched
        self.switchedLaunch = switchedLaunch
        self.replacedOutcome = replacedOutcome
        self.liveGuestsAfterSwitch = liveGuestsAfterSwitch
        self.catalogOrder = catalogOrder
        self.removeApp = removeApp
        self.deleteProject = deleteProject
        self.parity = parity
        self.deleteDuringLaunch = deleteDuringLaunch
        self.deleteWhileExiting = deleteWhileExiting
        self.preLaunchLogHasPreflightLine = preLaunchLogHasPreflightLine
    }
}

/// Pass/fail for the `-home-e2e` scenario. The scenario names two projects, "A" launched first and "B" second, so
/// the expected tile order is B, A.
public enum HomeE2EVerdict {
    public static let expectedOrder = ["B", "A"]

    public static func evaluate(_ o: HomeE2EObservations) -> (pass: Bool, reasons: [String]) {
        var reasons: [String] = []
        if let error = o.setupError { reasons.append("setup failed: \(error)") }
        if !o.buildsLaunched { reasons.append("the two projects didn't both build, package and launch") }
        reasons += switchReasons(o)
        if o.catalogOrder != expectedOrder {
            reasons.append("tiles ordered \(o.catalogOrder), expected \(expectedOrder): the home launch didn't record when it happened")
        }
        reasons += removalReasons(o.removeApp, label: "removing an app")
        reasons += removalReasons(o.deleteProject, label: "deleting a project")
        if !o.projectGoneAfterDelete { reasons.append("after deleting a project, the project is still in the store") }
        reasons += parityReasons(o.parity)
        reasons += deleteDuringLaunchReasons(o.deleteDuringLaunch)
        reasons += deleteWhileExitingReasons(o.deleteWhileExiting)
        if !o.preLaunchLogHasPreflightLine {
            reasons.append("a launch that failed preflight kept no log line: the run folder wasn't created before the first line")
        }
        return (reasons.isEmpty, reasons)
    }

    private static func switchReasons(_ o: HomeE2EObservations) -> [String] {
        var reasons: [String] = []
        let launch = o.switchedLaunch
        if launch.outcome != "launched" { reasons.append("the home launch ended \(launch.outcome), expected launched") }
        if launch.source != "home" { reasons.append("the home launch's record says source \(launch.source), expected home") }
        if launch.tapToFirstSceneMs == nil { reasons.append("the home launch recorded no tap-to-first-scene time") }
        if launch.hasBuildSection { reasons.append("the home launch's result.json has a build section") }
        if o.replacedOutcome != "replaced" {
            reasons.append("the first app's record ended \(o.replacedOutcome ?? "nothing"), expected replaced")
        }
        if o.liveGuestsAfterSwitch != 1 {
            reasons.append("\(o.liveGuestsAfterSwitch) guests alive after switching apps, expected 1")
        }
        return reasons
    }

    private static func removalReasons(_ removal: HomeE2EObservations.Removal, label: String) -> [String] {
        let existed = [(removal.bundleExistedBefore, "bundle"), (removal.dataExistedBefore, "data folder")]
            .filter { !$0.0 }
            .map { "before \(label), the \($0.1) didn't exist, so its removal proves nothing" }
        let leftovers = [(removal.tileGone, "its tile"), (removal.bundleGone, "its bundle"), (removal.dataGone, "its data folder")]
            .filter { !$0.0 }
            .map { "after \(label), \($0.1) is still there" }
        return existed + leftovers
    }

    private static func parityReasons(_ cases: [HomeE2EObservations.ParityCase]) -> [String] {
        guard !cases.isEmpty else { return ["the parity step never ran"] }
        return cases.compactMap { c in
            guard c.build == c.expected, c.home == c.expected else {
                return "\(c.name): Build & Run gave \(c.build ?? "nothing"), home gave \(c.home ?? "nothing"), expected \(c.expected) from both"
            }
            return nil
        }
    }

    private static func deleteWhileExitingReasons(_ d: HomeE2EObservations.DeleteWhileExiting) -> [String] {
        var reasons: [String] = []
        if !d.launchFailedAsBeingDeleted && !d.removalRefused {
            reasons.append("a launch during a removal's exit wait was neither failed nor was the removal refused (launch ended \(d.launchOutcome))")
        }
        if d.launchOutcome == "launched" && !d.bundleIntact {
            reasons.append("a guest launched from a bundle that was deleted")
        }
        if !d.removalRefused && d.bundleIntact {
            reasons.append("removal reported success but the bundle remains")
        }
        if !d.removalRefused && d.liveGuestsAfter != 0 {
            reasons.append("\(d.liveGuestsAfter) guests still run after their app was removed")
        }
        return reasons
    }

    private static func deleteDuringLaunchReasons(_ d: HomeE2EObservations.DeleteDuringLaunch) -> [String] {
        var reasons: [String] = []
        if !d.refusedWithLaunchInProgress { reasons.append("deleting during a launch wasn't refused with launchInProgress") }
        if !d.bundleIntactWhileHeld { reasons.append("deleting during a launch damaged the app being launched") }
        if !d.launchCompleted { reasons.append("the launch held during the delete didn't complete") }
        if !d.projectKeptWhenRefused { reasons.append("a refused project delete removed the project anyway, so it can't be retried") }
        if !d.removedAfterRelease { reasons.append("the app couldn't be removed once its launch finished") }
        return reasons
    }
}
