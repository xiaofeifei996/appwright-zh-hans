import Testing
@testable import EditRunKit

@Suite struct E2EVerdictTests {
    private static let mib: UInt64 = 1 << 20

    private static func ok(_ name: String, footprintMiB: UInt64 = 200) -> E2EBuild {
        E2EBuild(name: name, succeeded: true, errorCount: 0, firstErrorFile: nil, firstErrorLine: nil,
                 hasGuest: true, launched: true, footprintAfterBytes: footprintMiB * mib)
    }

    private static let failed = E2EBuild(name: "broken", succeeded: false, errorCount: 1, firstErrorFile: "ContentView.swift",
                                         firstErrorLine: 14, hasGuest: false, launched: false, footprintAfterBytes: 200 * mib)

    private static var good: [E2EBuild] {
        [ok("template"), failed, ok("fixed")] + (1...5).map { ok("edit\($0)") }
            + [ok(E2EVerdict.afterCrashName), ok(E2EVerdict.withSheetName)]
    }

    private static let crashed = E2ECrash(recordedOutcome: "crashed", hasLastExit: true)

    private static let reachable = E2ESheetLaunch(coverOnScreenAfterLaunch: true, coverOnScreenAfterShowApp: true)

    private static let settled = E2ERebuildRace(liveGuestsAfterLateStart: 1, newestGuestAlive: true)

    private static let recovered = E2ECoverRecovery(coverOnScreenAfterLongAlert: true, coverOnScreenAfterSheetDismissed: true)

    private func evaluate(_ builds: [E2EBuild], crash: E2ECrash? = crashed, sheet: E2ESheetLaunch? = reachable,
                          race: E2ERebuildRace? = settled,
                          recovery: E2ECoverRecovery? = recovered) -> (pass: Bool, reasons: [String]) {
        E2EVerdict.evaluate(builds, crash: crash, sheet: sheet, rebuildRace: race, coverRecovery: recovery,
                            expectedErrorFile: "ContentView.swift", expectedErrorLine: 14)
    }

    @Test func passesWhenEveryRuleHolds() {
        let verdict = evaluate(Self.good)
        #expect(verdict.pass)
        #expect(verdict.reasons.isEmpty)
    }

    @Test func failsWithFewerThanSevenBuilds() {
        #expect(!evaluate(Array(Self.good.prefix(6))).pass)
    }

    @Test func failsWhenTheErrorIsMappedToTheWrongLine() {
        var builds = Self.good
        builds[1] = E2EBuild(name: "broken", succeeded: false, errorCount: 1, firstErrorFile: "ContentView.swift",
                             firstErrorLine: 3, hasGuest: false, launched: false, footprintAfterBytes: 200 * Self.mib)
        #expect(!evaluate(builds).pass)
    }

    @Test func failsWhenTheErrorHasNoFile() {
        var builds = Self.good
        builds[1] = E2EBuild(name: "broken", succeeded: false, errorCount: 1, firstErrorFile: nil,
                             firstErrorLine: 14, hasGuest: false, launched: false, footprintAfterBytes: 200 * Self.mib)
        #expect(!evaluate(builds).pass)
    }

    @Test func failsWhenTheBrokenBuildSucceeds() {
        var builds = Self.good
        builds[1] = Self.ok("broken")
        #expect(!evaluate(builds).pass)
    }

    @Test func failsWhenAFailedBuildStillPackagesOrLaunches() {
        var packaged = Self.good
        packaged[1] = E2EBuild(name: "broken", succeeded: false, errorCount: 1, firstErrorFile: "ContentView.swift",
                               firstErrorLine: 14, hasGuest: true, launched: false, footprintAfterBytes: 200 * Self.mib)
        var launchedAnyway = Self.good
        launchedAnyway[1] = E2EBuild(name: "broken", succeeded: false, errorCount: 1, firstErrorFile: "ContentView.swift",
                                firstErrorLine: 14, hasGuest: false, launched: true, footprintAfterBytes: 200 * Self.mib)
        #expect(!evaluate(packaged).pass)
        #expect(!evaluate(launchedAnyway).pass)
    }

    @Test func failsWhenASuccessfulBuildLacksGuestOrLaunch() {
        var builds = Self.good
        builds[4] = E2EBuild(name: "edit2", succeeded: true, errorCount: 0, firstErrorFile: nil, firstErrorLine: nil,
                             hasGuest: true, launched: false, footprintAfterBytes: 200 * Self.mib)
        #expect(!evaluate(builds).pass)
    }

    @Test func aFailedBuildThatLaunchesAnythingFails() {
        var builds = Self.good
        builds[1] = E2EBuild(name: "broken", succeeded: false, errorCount: 1, firstErrorFile: "ContentView.swift",
                             firstErrorLine: 14, hasGuest: false, launched: true, footprintAfterBytes: 200 * Self.mib)
        let v = evaluate(builds)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("launched despite the error") })
    }

    @Test func aSuccessfulBuildThatNeverShowedASceneFails() {
        // The launcher never presented the controller, so the guest never started and the launch timed out.
        var builds = Self.good
        builds[2] = E2EBuild(name: "fixed", succeeded: true, errorCount: 0, firstErrorFile: nil, firstErrorLine: nil,
                             hasGuest: true, launched: false, footprintAfterBytes: 200 * Self.mib)
        let v = evaluate(builds)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("fixed") && $0.contains("didn't launch") })
    }

    @Test func failsWhenTheCrashIsNotRecordedAsACrash() {
        for outcome in [nil, "launched", "stopped"] as [String?] {
            let v = evaluate(Self.good, crash: E2ECrash(recordedOutcome: outcome, hasLastExit: true))
            #expect(!v.pass, "\(outcome ?? "nil")")
            #expect(v.reasons.contains { $0.contains("crash") })
        }
    }

    @Test func failsWhenACrashLeavesNoExitInfo() {
        let v = evaluate(Self.good, crash: E2ECrash(recordedOutcome: "crashed", hasLastExit: false))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("exit info") })
    }

    @Test func failsWhenNoCrashStepRan() {
        #expect(!evaluate(Self.good, crash: nil).pass)
    }

    @Test func failsWhenTheEditorDoesNotBuildAfterTheCrash() {
        var builds = Array(Self.good.dropLast())
        #expect(!evaluate(builds).pass)
        builds.append(E2EBuild(name: E2EVerdict.afterCrashName, succeeded: true, errorCount: 0, firstErrorFile: nil,
                               firstErrorLine: nil, hasGuest: true, launched: false, footprintAfterBytes: 200 * Self.mib))
        #expect(!evaluate(builds).pass)
    }

    @Test func failsWhenFootprintGrowsMoreThan50MiBOverBuild2() {
        var builds = Self.good
        builds[7] = Self.ok("edit5", footprintMiB: 251)
        #expect(!evaluate(builds).pass)
        builds[7] = Self.ok("edit5", footprintMiB: 250)
        #expect(evaluate(builds).pass)
    }

    @Test func failsWhenALaunchWithASheetOpenNeverReachedTheScreen() {
        let v = evaluate(Self.good, sheet: E2ESheetLaunch(coverOnScreenAfterLaunch: false, coverOnScreenAfterShowApp: true))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("sheet") && $0.contains("on screen") })
    }

    @Test func failsWhenShowAppCannotBringTheGuestBack() {
        let v = evaluate(Self.good, sheet: E2ESheetLaunch(coverOnScreenAfterLaunch: true, coverOnScreenAfterShowApp: false))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("Show app") })
    }

    @Test func failsWhenTheSheetStepNeverRan() {
        let v = evaluate(Array(Self.good.dropLast()), sheet: nil)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("sheet") })
    }

    @Test func failsWhenTheSheetBuildDidNotLaunch() {
        var builds = Self.good
        builds[builds.count - 1] = E2EBuild(name: E2EVerdict.withSheetName, succeeded: true, errorCount: 0, firstErrorFile: nil,
                                            firstErrorLine: nil, hasGuest: true, launched: false, footprintAfterBytes: 200 * Self.mib)
        #expect(!evaluate(builds).pass)
    }

    @Test func failsWhenAGuestReplacedBeforeItStartedKeepsRunningUnowned() {
        let v = evaluate(Self.good, race: E2ERebuildRace(liveGuestsAfterLateStart: 2, newestGuestAlive: true))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("2 guests") && $0.contains("expected 1") })
    }

    @Test func failsWhenTheLateStartKilledTheNewestGuest() {
        let v = evaluate(Self.good, race: E2ERebuildRace(liveGuestsAfterLateStart: 0, newestGuestAlive: false))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("newest guest") })
    }

    @Test func failsWhenTheRebuildRaceNeverRan() {
        let v = evaluate(Self.good, race: nil)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("rebuild") })
    }

    @Test func failsWhenShowAppIsDeadAfterALongAlert() {
        let v = evaluate(Self.good, recovery: E2ECoverRecovery(coverOnScreenAfterLongAlert: false, coverOnScreenAfterSheetDismissed: true))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("alert") })
    }

    @Test func failsWhenShowAppIsDeadAfterTheHostSheetWasDismissed() {
        let v = evaluate(Self.good, recovery: E2ECoverRecovery(coverOnScreenAfterLongAlert: true, coverOnScreenAfterSheetDismissed: false))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("sheet was dismissed") })
    }

    @Test func failsWhenTheCoverRecoveryStepNeverRan() {
        #expect(!evaluate(Self.good, recovery: nil).pass)
    }
}
