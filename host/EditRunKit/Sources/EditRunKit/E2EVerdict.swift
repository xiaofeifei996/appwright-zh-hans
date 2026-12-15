import Foundation

/// What the `-e2e` scenario records about one build.
public struct E2EBuild: Codable, Equatable, Sendable {
    public let name: String
    public let succeeded: Bool
    public let errorCount: Int
    public let firstErrorFile: String?
    public let firstErrorLine: Int?
    /// A guest IPA was packaged.
    public let hasGuest: Bool
    /// The run's `result.json` records a launch with outcome `launched`: the guest showed its first scene.
    public let launched: Bool
    public let footprintAfterBytes: UInt64?

    public init(name: String, succeeded: Bool, errorCount: Int, firstErrorFile: String?, firstErrorLine: Int?,
                hasGuest: Bool, launched: Bool, footprintAfterBytes: UInt64?) {
        self.name = name
        self.succeeded = succeeded
        self.errorCount = errorCount
        self.firstErrorFile = firstErrorFile
        self.firstErrorLine = firstErrorLine
        self.hasGuest = hasGuest
        self.launched = launched
        self.footprintAfterBytes = footprintAfterBytes
    }
}

/// What the `-e2e` scenario saw after killing the guest from outside (the stub's `simulateCrash()`).
public struct E2ECrash: Codable, Equatable, Sendable {
    /// The launch record's outcome once the guest died; "crashed" is the only pass.
    public let recordedOutcome: String?
    /// The launcher kept exit info for the editor's "App stopped" notice.
    public let hasLastExit: Bool

    public init(recordedOutcome: String?, hasLastExit: Bool) {
        self.recordedOutcome = recordedOutcome
        self.hasLastExit = hasLastExit
    }
}

/// What the `-e2e` scenario saw when a build launched while a child sheet (Status) was open. The cover state is the
/// view's own report that it is on screen, not the launcher's intent to show it.
public struct E2ESheetLaunch: Codable, Equatable, Sendable {
    /// The guest cover was on screen after the launch settled.
    public let coverOnScreenAfterLaunch: Bool
    /// After Back, "Show app" brought it on screen again.
    public let coverOnScreenAfterShowApp: Bool

    public init(coverOnScreenAfterLaunch: Bool, coverOnScreenAfterShowApp: Bool) {
        self.coverOnScreenAfterLaunch = coverOnScreenAfterLaunch
        self.coverOnScreenAfterShowApp = coverOnScreenAfterShowApp
    }
}

/// What the `-e2e` scenario saw when a guest was replaced before it started and then started late: its process
/// must not be left running with no owner.
public struct E2ERebuildRace: Codable, Equatable, Sendable {
    /// Guest processes alive once the replaced guest's late start had been handled; 1 (the newest) is the only pass.
    public let liveGuestsAfterLateStart: Int
    public let newestGuestAlive: Bool

    public init(liveGuestsAfterLateStart: Int, newestGuestAlive: Bool) {
        self.liveGuestsAfterLateStart = liveGuestsAfterLateStart
        self.newestGuestAlive = newestGuestAlive
    }
}

/// What the `-e2e` scenario saw when the guest cover could not be presented for a while, or was taken down by
/// UIKit: Show app must still bring the guest on screen. Read from the cover view's own appear/disappear.
public struct E2ECoverRecovery: Codable, Equatable, Sendable {
    /// A launch with an alert held on top for longer than any retry cap, then Back and Show app.
    public let coverOnScreenAfterLongAlert: Bool
    /// The sheet the cover was presented from was dismissed by code, then Back and Show app.
    public let coverOnScreenAfterSheetDismissed: Bool

    public init(coverOnScreenAfterLongAlert: Bool, coverOnScreenAfterSheetDismissed: Bool) {
        self.coverOnScreenAfterLongAlert = coverOnScreenAfterLongAlert
        self.coverOnScreenAfterSheetDismissed = coverOnScreenAfterSheetDismissed
    }
}

/// Pass/fail for the `-e2e` scenario: the second build is the deliberately broken one, and after the last good
/// build the guest is crashed and the editor must still build (the `afterCrashName` build).
public enum E2EVerdict {
    public static let minimumBuilds = 7
    public static let footprintBudgetBytes: UInt64 = 50 << 20
    /// Index of the deliberately broken build; its footprint is also the growth baseline (plan: "build 2").
    public static let brokenIndex = 1
    /// The build that runs after the crash, proving the editor survived it.
    public static let afterCrashName = "afterCrash"
    /// The build that launches while the Status sheet is open.
    public static let withSheetName = "withSheet"

    public static func evaluate(_ builds: [E2EBuild], crash: E2ECrash?, sheet: E2ESheetLaunch?, rebuildRace: E2ERebuildRace?, coverRecovery: E2ECoverRecovery?, expectedErrorFile: String, expectedErrorLine: Int)
        -> (pass: Bool, reasons: [String]) {
        var reasons: [String] = []
        if builds.count < minimumBuilds { reasons.append("only \(builds.count) builds ran, need \(minimumBuilds)") }
        for (index, build) in builds.enumerated() {
            let label = "build \(index + 1) (\(build.name))"
            if index == brokenIndex {
                if build.succeeded { reasons.append("\(label) succeeded but contains a type error") }
                if build.errorCount != 1 { reasons.append("\(label) reported \(build.errorCount) errors, expected 1") }
                if build.firstErrorFile != expectedErrorFile || build.firstErrorLine != expectedErrorLine {
                    reasons.append("\(label) error mapped to \(build.firstErrorFile ?? "no file"):\(build.firstErrorLine.map(String.init) ?? "?"), expected \(expectedErrorFile):\(expectedErrorLine)")
                }
                if build.hasGuest { reasons.append("\(label) packaged a guest despite the error") }
                if build.launched { reasons.append("\(label) launched despite the error") }
            } else {
                if !build.succeeded { reasons.append("\(label) failed") }
                if !build.hasGuest { reasons.append("\(label) packaged no guest") }
                if !build.launched { reasons.append("\(label) didn't launch: no first scene was recorded") }
            }
        }
        if builds.count > brokenIndex, let baseline = builds[brokenIndex].footprintAfterBytes {
            for (index, build) in builds.enumerated() where index > brokenIndex {
                if let after = build.footprintAfterBytes, after > baseline, after - baseline > footprintBudgetBytes {
                    reasons.append("build \(index + 1) (\(build.name)) footprint +\((after - baseline) >> 20) MiB over build \(brokenIndex + 1)")
                }
            }
        }
        reasons += crashReasons(crash, builds: builds)
        reasons += sheetReasons(sheet, builds: builds)
        reasons += rebuildRaceReasons(rebuildRace)
        reasons += coverRecoveryReasons(coverRecovery)
        return (reasons.isEmpty, reasons)
    }

    private static func sheetReasons(_ sheet: E2ESheetLaunch?, builds: [E2EBuild]) -> [String] {
        guard let sheet, builds.contains(where: { $0.name == withSheetName }) else {
            return ["no launch with a sheet open ran"]
        }
        var reasons: [String] = []
        if !sheet.coverOnScreenAfterLaunch { reasons.append("with a sheet open, the launched guest never came on screen") }
        if !sheet.coverOnScreenAfterShowApp { reasons.append("with a sheet open, Show app couldn't bring the guest back on screen") }
        return reasons
    }

    private static func coverRecoveryReasons(_ recovery: E2ECoverRecovery?) -> [String] {
        guard let recovery else { return ["the cover recovery step (long alert, dismissed host sheet) never ran"] }
        var reasons: [String] = []
        if !recovery.coverOnScreenAfterLongAlert {
            reasons.append("after an alert sat on top through a launch, Show app couldn't bring the guest on screen")
        }
        if !recovery.coverOnScreenAfterSheetDismissed {
            reasons.append("after the sheet was dismissed under the cover, Show app couldn't bring the guest on screen")
        }
        return reasons
    }

    private static func rebuildRaceReasons(_ race: E2ERebuildRace?) -> [String] {
        guard let race else { return ["no rebuild before the first guest started ran"] }
        var reasons: [String] = []
        if race.liveGuestsAfterLateStart != 1 {
            reasons.append("\(race.liveGuestsAfterLateStart) guests alive after a replaced guest started late, expected 1: a guest runs with no owner")
        }
        if !race.newestGuestAlive { reasons.append("the replaced guest's late start took the newest guest down") }
        return reasons
    }

    private static func crashReasons(_ crash: E2ECrash?, builds: [E2EBuild]) -> [String] {
        guard let crash else { return ["no crash step ran"] }
        var reasons: [String] = []
        if crash.recordedOutcome != "crashed" {
            reasons.append("the killed guest was recorded as \(crash.recordedOutcome ?? "nothing"), expected crashed")
        }
        if !crash.hasLastExit { reasons.append("the crash left no exit info for the editor") }
        if !builds.contains(where: { $0.name == afterCrashName && $0.succeeded && $0.launched }) {
            reasons.append("the editor didn't build and launch again after the crash")
        }
        return reasons
    }
}
