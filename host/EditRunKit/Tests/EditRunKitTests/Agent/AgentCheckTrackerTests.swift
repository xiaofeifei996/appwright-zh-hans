import Foundation
import Testing
@testable import EditRunKit

/// A sleep the test opens by hand, so the Done and toast holds never wait on the wall clock. Once open, every sleep
/// (waiting or still to come) returns at once.
private final class ManualSleep: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private var asked: [Duration] = []
    var requested: [Duration] { lock.withLock { asked } }

    func sleep(_ duration: Duration) async throws {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow = lock.withLock { () -> Bool in
                asked.append(duration)
                if isOpen { return true }
                waiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
        try Task.checkCancellation()
    }

    func open() {
        let released = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            isOpen = true
            defer { waiters = [] }
            return waiters
        }
        released.forEach { $0.resume() }
    }
}

private struct Boom: Error {}

private let start = Date(timeIntervalSince1970: 1_000)
private let final5 = AgentAppRunRequest(seconds: 5, isFinal: true)
private let mid3 = AgentAppRunRequest(seconds: 3, isFinal: false)
private let healthyOpen = AgentAppRunReport(outcome: .running, ranForMs: 5000, leftOpen: true)

@MainActor
private func makeTracker(_ sleep: ManualSleep = ManualSleep()) -> AgentCheckTracker {
    AgentCheckTracker(now: { start }, sleep: { try await sleep.sleep($0) })
}

@MainActor @Suite struct AgentCheckTrackerTests {
    @Test func nothingIsShownOutsideAnAgentCheck() {
        let tracker = makeTracker()
        #expect(tracker.current == nil)
        // A user's own launch only clears a lingering Done; it never shows a check.
        tracker.launchStarted()
        #expect(tracker.current == nil)
    }

    @Test func theCheckIsShownWhileItRunsWithItsWindowOnceWatchingStarts() async throws {
        let tracker = makeTracker()
        var seen: [AgentCheckPresentation?] = []
        _ = try await tracker.perform(final5) {
            seen.append(tracker.current)
            tracker.watchStarted()
            seen.append(tracker.current)
            return AgentAppRunReport(outcome: .running, ranForMs: 5000)
        }
        #expect(seen[0]?.phase == .opening)
        #expect(seen[0]?.isFinal == true && seen[0]?.seconds == 5)
        #expect(seen[1]?.phase == .checking(since: start))
    }

    @Test(arguments: [AgentAppRunReport(outcome: .running, ranForMs: 3000),
                      AgentAppRunReport(outcome: .crashed, ranForMs: 300),
                      AgentAppRunReport(outcome: .launchFailed),
                      AgentAppRunReport(outcome: .stoppedByUser, ranForMs: 900),
                      AgentAppRunReport(outcome: .unavailable)])
    func aCheckThatClosesTheAppClearsAtOnce(report: AgentAppRunReport) async throws {
        let tracker = makeTracker()
        _ = try await tracker.perform(mid3) { tracker.watchStarted(); return report }
        #expect(tracker.current == nil)
    }

    @Test func aThrowingCheckClearsAndRethrows() async {
        let tracker = makeTracker()
        await #expect(throws: CancellationError.self) {
            _ = try await tracker.perform(final5) { tracker.watchStarted(); throw CancellationError() }
        }
        #expect(tracker.current == nil)
        await #expect(throws: Boom.self) {
            _ = try await tracker.perform(mid3) { throw Boom() }
        }
        #expect(tracker.current == nil)
        #expect(tracker.toast == nil)
    }

    @Test func aCheckThatLeavesTheAppOpenShowsDoneThenClearsAfterTheHold() async throws {
        let sleep = ManualSleep()
        let tracker = makeTracker(sleep)
        _ = try await tracker.perform(final5) { tracker.watchStarted(); return healthyOpen }
        #expect(tracker.current?.phase == .done)
        #expect(tracker.toast == nil)
        sleep.open()
        await tracker.settle()
        #expect(tracker.current == nil)
        #expect(sleep.requested.contains(AgentCheckPresentation.doneHold))
    }

    @Test func theAppClosingOrAUserLaunchEndsTheDoneHoldEarly() async throws {
        let tracker = makeTracker()
        _ = try await tracker.perform(final5) { healthyOpen }
        tracker.guestDismissed()
        #expect(tracker.current == nil)

        _ = try await tracker.perform(final5) { healthyOpen }
        tracker.launchStarted()
        #expect(tracker.current == nil)
    }

    @Test func aStaleDoneHoldNeverClearsTheNextCheck() async throws {
        let sleep = ManualSleep()
        let tracker = makeTracker(sleep)
        _ = try await tracker.perform(final5) { healthyOpen }
        _ = try await tracker.perform(mid3) {
            sleep.open()
            await tracker.settle()
            #expect(tracker.current?.phase == .opening)
            return AgentAppRunReport(outcome: .running)
        }
        #expect(tracker.current == nil)
    }

    @Test func theGuestGoingAwayMidCheckLeavesTheCheckToItsOwnEnd() async throws {
        let tracker = makeTracker()
        _ = try await tracker.perform(mid3) {
            tracker.watchStarted()
            tracker.guestDismissed()
            tracker.launchStarted()
            #expect(tracker.current?.phase == .checking(since: start))
            return AgentAppRunReport(outcome: .stoppedByUser)
        }
        #expect(tracker.current == nil)
    }

    @Test func aClosedCheckRaisesAToastThatSaysHowItWent() async throws {
        let tracker = makeTracker()
        _ = try await tracker.perform(mid3) { AgentAppRunReport(outcome: .running) }
        #expect(tracker.toast?.text == "Check finished")
        #expect(tracker.toast?.isProblem == false)
        _ = try await tracker.perform(final5) { AgentAppRunReport(outcome: .crashed) }
        #expect(tracker.toast?.text == "Check found a problem")
        #expect(tracker.toast?.isProblem == true)
        let id = try #require(tracker.toast?.id)
        tracker.dismissToast(id)
        #expect(tracker.toast == nil)
    }

    @Test func theToastGoesAwayByItselfAfterItsHold() async throws {
        let sleep = ManualSleep()
        let tracker = makeTracker(sleep)
        _ = try await tracker.perform(mid3) { AgentAppRunReport(outcome: .running) }
        #expect(tracker.toast != nil)
        sleep.open()
        await tracker.settle()
        #expect(tracker.toast == nil)
        #expect(sleep.requested == [AgentCheckToast.hold])
    }

    @Test(arguments: [AgentAppRunOutcome.stoppedByUser, .unavailable])
    func aStoppedOrUnavailableCheckRaisesNoToast(outcome: AgentAppRunOutcome) async throws {
        let tracker = makeTracker()
        _ = try await tracker.perform(mid3) { AgentAppRunReport(outcome: outcome) }
        #expect(tracker.toast == nil)
    }

    @Test func aStaleToastDismissalKeepsTheNewerToast() async throws {
        let tracker = makeTracker()
        _ = try await tracker.perform(mid3) { AgentAppRunReport(outcome: .running) }
        let first = try #require(tracker.toast?.id)
        _ = try await tracker.perform(mid3) { AgentAppRunReport(outcome: .launchFailed) }
        tracker.dismissToast(first)
        #expect(tracker.toast?.text == "Check found a problem")
    }

    @Test func theCountdownRunsFromTheWindowStartAndStopsAtZero() {
        let shown = AgentCheckPresentation(id: 1, seconds: 5, isFinal: true, phase: .checking(since: start))
        #expect(shown.remainingFraction(at: start) == 1)
        #expect(shown.remainingFraction(at: start.addingTimeInterval(2.5)) == 0.5)
        #expect(shown.remainingFraction(at: start.addingTimeInterval(9)) == 0)
        #expect(shown.secondsLeft(at: start.addingTimeInterval(0.2)) == 5)
        #expect(shown.secondsLeft(at: start.addingTimeInterval(4.1)) == 1)
        #expect(shown.secondsLeft(at: start.addingTimeInterval(7)) == 0)
        let opening = AgentCheckPresentation(id: 1, seconds: 5, isFinal: true, phase: .opening)
        #expect(opening.remainingFraction(at: start) == 1)
        #expect(opening.secondsLeft(at: start) == 5)
    }

    @Test func drivingStepsNamesTheStepKeepsTouchesBlockedAndDropsTheCountdown() async throws {
        let tracker = makeTracker()
        var seen: [AgentCheckPresentation?] = []
        _ = try await tracker.perform(mid3) {
            tracker.watchStarted()
            tracker.stepStarted(0, of: 5)
            seen.append(tracker.current)
            tracker.stepStarted(1, of: 5)
            seen.append(tracker.current)
            tracker.stepStarted(5, of: 5)   // the trailing capture of the final screen counts as the last step
            seen.append(tracker.current)
            return AgentAppRunReport(outcome: .running)
        }
        #expect(seen.map { $0?.phase } == [.driving(step: 1, of: 5), .driving(step: 2, of: 5), .driving(step: 5, of: 5)])
        #expect(seen.allSatisfy { $0?.blocksTouches == true })
        #expect(seen.allSatisfy { $0?.showsCountdown == false })
        #expect(seen[1]?.drivingText == "Step 2 of 5")
        #expect(tracker.current == nil)
    }

    @Test func theCountdownShowsOnlyWhileTheCheckIsOpeningOrWatching() {
        #expect(AgentCheckPresentation(id: 1, seconds: 5, isFinal: false, phase: .opening).showsCountdown)
        #expect(AgentCheckPresentation(id: 1, seconds: 5, isFinal: false, phase: .checking(since: start)).showsCountdown)
        #expect(!AgentCheckPresentation(id: 1, seconds: 5, isFinal: false, phase: .done).showsCountdown)
        #expect(AgentCheckPresentation(id: 1, seconds: 5, isFinal: false, phase: .checking(since: start)).drivingText == nil)
    }

    @Test func aStepReportOutsideACheckShowsNothing() {
        let tracker = makeTracker()
        tracker.stepStarted(0, of: 2)
        #expect(tracker.current == nil)
    }
}
