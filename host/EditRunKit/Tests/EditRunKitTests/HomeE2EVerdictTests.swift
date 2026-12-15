import Testing
import Foundation
@testable import EditRunKit

@Suite struct HomeE2EVerdictTests {
    private static let passing = HomeE2EObservations(
        setupError: nil,
        buildsLaunched: true,
        switchedLaunch: .init(outcome: "launched", source: "home", tapToFirstSceneMs: 120, hasBuildSection: false),
        replacedOutcome: "replaced",
        liveGuestsAfterSwitch: 1,
        catalogOrder: ["B", "A"],
        removeApp: .init(bundleExistedBefore: true, dataExistedBefore: true, tileGone: true, bundleGone: true, dataGone: true),
        deleteProject: .init(bundleExistedBefore: true, dataExistedBefore: true, tileGone: true, bundleGone: true, dataGone: true),
        parity: [
            .init(name: "certificateMissing", expected: "certificateMissing", build: "certificateMissing", home: "certificateMissing"),
            .init(name: "extensionMissing", expected: "extensionMissing", build: "extensionMissing", home: "extensionMissing"),
            .init(name: "signatureRejected", expected: "signatureRejected", build: "signatureRejected", home: "signatureRejected"),
        ],
        deleteDuringLaunch: .init(refusedWithLaunchInProgress: true, bundleIntactWhileHeld: true,
                                  launchCompleted: true, removedAfterRelease: true,
                                  projectKeptWhenRefused: true),
        deleteWhileExiting: .init(launchOutcome: "launchFailed", launchFailedAsBeingDeleted: true, removalRefused: false,
                                  bundleIntact: false, liveGuestsAfter: 0),
        projectGoneAfterDelete: true,
        preLaunchLogHasPreflightLine: true)

    private func verdict(_ change: (inout HomeE2EObservations) -> Void) -> (pass: Bool, reasons: [String]) {
        var observations = Self.passing
        change(&observations)
        return HomeE2EVerdict.evaluate(observations)
    }

    @Test func passingObservationsPass() {
        let result = HomeE2EVerdict.evaluate(Self.passing)
        #expect(result.pass)
        #expect(result.reasons.isEmpty)
    }

    @Test func setupErrorFails() {
        #expect(!verdict { $0.setupError = "no project" }.pass)
    }

    @Test func buildPathLaunchesMustHaveWorked() {
        #expect(!verdict { $0.buildsLaunched = false }.pass)
    }

    @Test func homeLaunchMustBeLaunchedFromHomeWithTimingAndNoBuildSection() {
        #expect(!verdict { $0.switchedLaunch.outcome = "launchFailed" }.pass)
        #expect(!verdict { $0.switchedLaunch.source = "build" }.pass)
        #expect(!verdict { $0.switchedLaunch.tapToFirstSceneMs = nil }.pass)
        #expect(!verdict { $0.switchedLaunch.hasBuildSection = true }.pass)
    }

    @Test func theFirstAppMustEndAsReplacedAndOnlyOneGuestMayRun() {
        #expect(!verdict { $0.replacedOutcome = "stopped" }.pass)
        #expect(!verdict { $0.replacedOutcome = nil }.pass)
        #expect(!verdict { $0.liveGuestsAfterSwitch = 2 }.pass)
        #expect(!verdict { $0.liveGuestsAfterSwitch = 0 }.pass)
    }

    @Test func mostRecentlyLaunchedAppComesFirst() {
        #expect(!verdict { $0.catalogOrder = ["A", "B"] }.pass)
    }

    @Test func removingAnAppTakesItsTileBundleAndDataAway() {
        #expect(!verdict { $0.removeApp.tileGone = false }.pass)
        #expect(!verdict { $0.removeApp.bundleGone = false }.pass)
        #expect(!verdict { $0.removeApp.dataGone = false }.pass)
    }

    @Test func deletingAProjectRemovesItsInstall() {
        #expect(!verdict { $0.deleteProject.tileGone = false }.pass)
        #expect(!verdict { $0.deleteProject.bundleGone = false }.pass)
        #expect(!verdict { $0.deleteProject.dataGone = false }.pass)
    }

    @Test func aRemovalOfSomethingThatNeverExistedProvesNothing() {
        #expect(!verdict { $0.removeApp.bundleExistedBefore = false }.pass)
        #expect(!verdict { $0.removeApp.dataExistedBefore = false }.pass)
        #expect(!verdict { $0.deleteProject.bundleExistedBefore = false }.pass)
        #expect(!verdict { $0.deleteProject.dataExistedBefore = false }.pass)
    }

    @Test func aDeleteThatCouldNotRemoveTheInstallMustKeepTheProject() {
        #expect(!verdict { $0.deleteDuringLaunch.projectKeptWhenRefused = false }.pass)
    }

    @Test func aDeleteThatSucceededMustRemoveTheProjectToo() {
        #expect(!verdict { $0.projectGoneAfterDelete = false }.pass)
    }

    @Test func homeAndBuildPathsMustAgreeOnEveryPreflightAndSignOutcome() {
        let disagree = verdict { $0.parity[1] = .init(name: "extensionMissing", expected: "extensionMissing",
                                                      build: "extensionMissing", home: "launched") }
        #expect(!disagree.pass)
        #expect(disagree.reasons.contains { $0.contains("extensionMissing") })
        // Both paths agreeing on the wrong outcome is still a failure.
        #expect(!verdict { $0.parity[0] = .init(name: "certificateMissing", expected: "certificateMissing",
                                                build: "launched", home: "launched") }.pass)
        #expect(!verdict { $0.parity = [] }.pass)
    }

    @Test func deleteDuringLaunchMustBeRefusedThenSucceedOnceTheLaunchFinishes() {
        #expect(!verdict { $0.deleteDuringLaunch.refusedWithLaunchInProgress = false }.pass)
        #expect(!verdict { $0.deleteDuringLaunch.bundleIntactWhileHeld = false }.pass)
        #expect(!verdict { $0.deleteDuringLaunch.launchCompleted = false }.pass)
        #expect(!verdict { $0.deleteDuringLaunch.removedAfterRelease = false }.pass)
    }

    @Test func aLaunchDuringTheExitWaitOfARemovalMustNotRunTheDeletedBundle() {
        // Either the launch is failed for the deletion, or the removal is refused: both are safe.
        #expect(verdict { $0.deleteWhileExiting = .init(launchOutcome: "launchFailed", launchFailedAsBeingDeleted: true,
                                                        removalRefused: false, bundleIntact: false, liveGuestsAfter: 0) }.pass)
        #expect(verdict { $0.deleteWhileExiting = .init(launchOutcome: "launched", launchFailedAsBeingDeleted: false,
                                                        removalRefused: true, bundleIntact: true, liveGuestsAfter: 1) }.pass)
        // Neither: the launch got through and the removal went ahead.
        #expect(!verdict { $0.deleteWhileExiting = .init(launchOutcome: "launchFailed", launchFailedAsBeingDeleted: false,
                                                         removalRefused: false, bundleIntact: false, liveGuestsAfter: 0) }.pass)
        // A guest launched and its bundle is gone.
        #expect(!verdict { $0.deleteWhileExiting = .init(launchOutcome: "launched", launchFailedAsBeingDeleted: false,
                                                         removalRefused: true, bundleIntact: false, liveGuestsAfter: 1) }.pass)
        // The removal reported success but the bundle is still on disk.
        #expect(!verdict { $0.deleteWhileExiting = .init(launchOutcome: "launchFailed", launchFailedAsBeingDeleted: true,
                                                         removalRefused: false, bundleIntact: true, liveGuestsAfter: 0) }.pass)
        // The removal went through but a guest still runs.
        #expect(!verdict { $0.deleteWhileExiting = .init(launchOutcome: "launchFailed", launchFailedAsBeingDeleted: true,
                                                         removalRefused: false, bundleIntact: false, liveGuestsAfter: 1) }.pass)
    }

    @Test func linesLoggedBeforeTheLaunchRecordExistMustSurvive() {
        #expect(!verdict { $0.preLaunchLogHasPreflightLine = false }.pass)
    }

    @Test func observationsRoundTripThroughJSON() throws {
        let data = try JSONEncoder().encode(Self.passing)
        #expect(try JSONDecoder().decode(HomeE2EObservations.self, from: data) == Self.passing)
    }
}
