import Testing
@testable import EditRunKit

@Suite struct GuestSessionTests {
    typealias S = GuestSession

    /// Drives the reducer through `events`, returning the final state and every effect in order.
    func run(from state: S.State = .idle, _ events: [S.Event]) -> (state: S.State, effects: [S.Effect]) {
        events.reduce((state, [])) { acc, event in
            let (next, effects) = S.reduce(acc.0, event)
            return (next, acc.1 + effects)
        }
    }

    func running(_ build: Int = 1, shown: Bool = true) -> S.State {
        run([.launchRequested(build: build), .controllerReady(build: build), .started(build: build),
             .firstScene(build: build)]).state
            .with(shown: shown)
    }

    @Test func launchFromIdlePreparesWithoutTerminating() {
        let (state, effects) = run([.launchRequested(build: 1)])
        #expect(state == .preparing(build: 1))
        #expect(effects.isEmpty)
    }

    @Test func theControllerIsPresentedAsSoonAsItExistsNotWhenTheGuestStarts() {
        // The extension request only starts once the controller's view loads, so `.started` can't come first.
        let (state, effects) = run([.launchRequested(build: 1), .controllerReady(build: 1)])
        #expect(effects == [.present])
        guard case .running(let guest) = state else { Issue.record("expected running, got \(state)"); return }
        #expect(guest.shown && !guest.hasStarted && !guest.hasShownScene)
    }

    @Test func startedAndFirstSceneOnlyTrackTheGuest() {
        let (state, effects) = run([.launchRequested(build: 1), .controllerReady(build: 1),
                                    .started(build: 1), .firstScene(build: 1)])
        #expect(effects == [.present, .recordLaunched(build: 1)])
        guard case .running(let guest) = state else { Issue.record("expected running, got \(state)"); return }
        #expect(guest.build == 1 && guest.shown && guest.hasStarted && guest.hasShownScene)
    }

    @Test func launchWhileRunningTerminatesTheOldGuestAndWaitsForItsExit() {
        let (state, effects) = S.reduce(running(1), .launchRequested(build: 2))
        guard case .replacing(let old, let next) = state else { Issue.record("expected replacing, got \(state)"); return }
        #expect(old.build == 1 && next == 2)
        #expect(effects.first == .terminateCurrent)
        #expect(effects.contains(.recordExit(build: 1, .replaced)))
        #expect(effects.contains(.dismiss))
    }

    @Test func theNewLaunchPreparesOnlyOnceTheOldGuestsExitIsConfirmed() {
        let waiting = run(from: running(1), [.launchRequested(build: 2)])
        // Nothing but the old guest's own end releases ownership: not Stop, not another event.
        #expect(S.reduce(waiting.state, .firstScene(build: 2)).0 == waiting.state)
        #expect(S.reduce(waiting.state, .stopRequested).0 == waiting.state)
        #expect(S.reduce(waiting.state, .exited(build: 1)).0 == .preparing(build: 2))
        #expect(S.reduce(waiting.state, .failed(build: 1, "gone")).0 == .preparing(build: 2))
    }

    @Test func aGuestReplacedBeforeItStartedLetsTheNewLaunchProceedAtOnce() {
        let (state, effects) = run(from: .preparing(build: 1), [.controllerReady(build: 1), .launchRequested(build: 2)])
        #expect(state == .preparing(build: 2))
        #expect(effects == [.present, .terminateCurrent, .recordExit(build: 1, .replaced), .dismiss])
    }

    @Test func aReplacedGuestsLateStartIsTerminatedAsAStray() {
        let (state, _) = run(from: .preparing(build: 1), [.controllerReady(build: 1), .launchRequested(build: 2)])
        let late = S.reduce(state, .started(build: 1))
        #expect(late.1 == [.terminateStray(build: 1)])
        #expect(late.0 == state)
    }

    @Test func stoppingAGuestThatNeverStartedEndsItAtOnce() {
        let (state, effects) = run(from: .idle, [.launchRequested(build: 1), .controllerReady(build: 1), .stopRequested])
        #expect(state == .exited(build: 1, .stopped))
        #expect(effects == [.present, .terminateCurrent, .recordExit(build: 1, .stopped), .dismiss])
    }

    @Test func aStoppedGuestsLateStartIsTerminatedAsAStray() {
        // Stop pressed before the extension finished starting: the SIGTERM found nothing to kill.
        let (state, _) = run(from: .idle, [.launchRequested(build: 1), .controllerReady(build: 1), .stopRequested])
        let late = S.reduce(state, .started(build: 1))
        #expect(late.1 == [.terminateStray(build: 1)])
        #expect(late.0 == state)
    }

    @Test func aStoppedGuestThatHadStartedStaysOwnedUntilItsExit() {
        let (state, _) = run(from: .idle, [.launchRequested(build: 1), .controllerReady(build: 1), .started(build: 1),
                                           .stopRequested])
        guard case .running = state else { Issue.record("ownership dropped: \(state)"); return }
        let exited = S.reduce(state, .exited(build: 1))
        #expect(exited.0 == .exited(build: 1, .stopped))
        #expect(exited.1.contains(.recordExit(build: 1, .stopped)))
    }

    @Test func stopThenRebuildKeepsTheStopReason() {
        let (state, effects) = run(from: running(1), [.stopRequested, .launchRequested(build: 2)])
        #expect(effects.contains(.recordExit(build: 1, .stopped)))
        #expect(!effects.contains(.recordExit(build: 1, .replaced)))
        guard case .replacing = state else { Issue.record("expected replacing, got \(state)"); return }
    }

    @Test func aTimedOutTerminationKeepsTheOldGuestOwnedUntilItReallyExits() {
        let waiting = run(from: running(1), [.launchRequested(build: 2)]).state
        let timedOut = S.reduce(waiting, .terminationTimedOut)
        guard case .replacing(_, let next) = timedOut.0 else { Issue.record("expected replacing, got \(timedOut.0)"); return }
        #expect(next == nil)
        // A late exit then settles on the recorded reason without a second record.
        let exited = S.reduce(timedOut.0, .exited(build: 1))
        #expect(exited.0 == .exited(build: 1, .replaced))
        #expect(exited.1.isEmpty)
        // And a retry waits again, terminating once more.
        let retry = S.reduce(timedOut.0, .launchRequested(build: 3))
        #expect(retry.1 == [.terminateCurrent])
    }

    @Test func aSupersededLaunchWhileWaitingJustRetargetsTheNext() {
        let waiting = run(from: running(1), [.launchRequested(build: 2), .launchRequested(build: 3)])
        #expect(S.reduce(waiting.state, .exited(build: 1)).0 == .preparing(build: 3))
    }

    @Test func aReplacedGuestsLateExitIsNotRecordedAgain() {
        let (state, effects) = run(from: running(1), [
            .launchRequested(build: 2), .exited(build: 1),
            .controllerReady(build: 2), .started(build: 2), .firstScene(build: 2),
        ])
        // Old exit: ignored. New guest unaffected.
        #expect(effects.filter { if case .recordExit = $0 { true } else { false } }
            == [.recordExit(build: 1, .replaced)])
        guard case .running(let guest) = state else { Issue.record("expected running, got \(state)"); return }
        #expect(guest.build == 2)
    }

    @Test func anUnrequestedExitIsACrash() {
        let (state, effects) = S.reduce(running(1), .exited(build: 1))
        #expect(state == .exited(build: 1, .crashed(lastError: nil)))
        #expect(effects.contains(.recordExit(build: 1, .crashed(lastError: nil))))
        #expect(effects.contains(.dismiss))
    }

    @Test func aCrashKeepsTheLastFailureMessage() {
        let (state, _) = run(from: running(1), [.failed(build: 1, "scene went away"), .exited(build: 1)])
        #expect(state == .exited(build: 1, .crashed(lastError: "scene went away")))
    }

    @Test func exitReasonComesFromTheRequestNotTheSignal() {
        // The same `exited` event reads as stopped after a Stop, crashed otherwise.
        let stopped = run(from: running(1), [.stopRequested, .exited(build: 1)])
        #expect(stopped.state == .exited(build: 1, .stopped))
        #expect(stopped.effects.contains(.terminateCurrent))
        #expect(stopped.effects.contains(.recordExit(build: 1, .stopped)))

        let crashed = run(from: running(1), [.exited(build: 1)])
        #expect(crashed.state == .exited(build: 1, .crashed(lastError: nil)))
    }

    @Test func stopHidesTheGuestAtOnceAndItsExitDoesNotDismissAgain() {
        let stopping = S.reduce(running(1, shown: true), .stopRequested)
        #expect(stopping.1 == [.terminateCurrent, .dismiss])
        let exited = S.reduce(stopping.0, .exited(build: 1))
        #expect(exited.0 == .exited(build: 1, .stopped))
        #expect(!exited.1.contains(.dismiss))
    }

    @Test func backKeepsTheGuestRunningAndShowBringsItBack() {
        let hidden = S.reduce(running(1), .backRequested)
        #expect(hidden.0 == running(1, shown: false))
        #expect(hidden.1 == [.dismiss])

        let shown = S.reduce(hidden.0, .showRequested)
        #expect(shown.0 == running(1, shown: true))
        #expect(shown.1 == [.present])
    }

    @Test func backAndShowAreNoOpsWhenAlreadyThatWay() {
        #expect(S.reduce(running(1, shown: true), .showRequested).1.isEmpty)
        #expect(S.reduce(running(1, shown: false), .backRequested).1.isEmpty)
        #expect(S.reduce(.idle, .showRequested).1.isEmpty)
    }

    @Test func failedBeforeTheFirstSceneIsALaunchFailure() {
        let (state, effects) = run([
            .launchRequested(build: 1), .controllerReady(build: 1), .failed(build: 1, "no scene"),
        ])
        #expect(state == .exited(build: 1, .launchFailed("no scene")))
        #expect(effects.contains(.recordExit(build: 1, .launchFailed("no scene"))))
        #expect(effects.contains(.dismiss))
    }

    @Test func failedWhilePreparingIsALaunchFailureAndDoesNotDismiss() {
        let (state, effects) = run([.launchRequested(build: 1), .failed(build: 1, "extension refused")])
        #expect(state == .exited(build: 1, .launchFailed("extension refused")))
        #expect(!effects.contains(.dismiss))
    }

    @Test func theExitThatFollowsALaunchFailureIsNotRecordedTwice() {
        let (_, effects) = run([
            .launchRequested(build: 1), .controllerReady(build: 1), .failed(build: 1, "boom"), .exited(build: 1),
        ])
        #expect(effects.filter { if case .recordExit = $0 { true } else { false } }.count == 1)
    }

    @Test func anExitWhileHiddenIsStillRecordedAndNeedsNoDismiss() {
        let (state, effects) = S.reduce(running(1, shown: false), .exited(build: 1))
        #expect(state == .exited(build: 1, .crashed(lastError: nil)))
        #expect(effects.contains(.recordExit(build: 1, .crashed(lastError: nil))))
        #expect(!effects.contains(.dismiss))
    }

    @Test func stoppingWhilePreparingCancelsTheLaunch() {
        let (state, effects) = run([.launchRequested(build: 1), .stopRequested])
        #expect(state == .exited(build: 1, .stopped))
        // No guest process exists yet, so there is nothing to terminate.
        #expect(effects == [.recordExit(build: 1, .stopped)])
    }

    @Test func aFailureAfterStopIsStillReportedAsStopped() {
        let (state, _) = run(from: running(1), [.stopRequested, .failed(build: 1, "boom")])
        #expect(state == .exited(build: 1, .stopped))
    }

    static let noScene = GuestSession.ExitReason.launchFailed("The app didn't show a scene.")

    @Test func aGuestThatNeverShowsASceneIsFailedAndTerminated() {
        let shown = run(from: .preparing(build: 1), [.controllerReady(build: 1), .started(build: 1)]).state
        let (state, effects) = S.reduce(shown, .firstSceneTimedOut(build: 1))
        #expect(effects == [.terminateCurrent, .recordExit(build: 1, Self.noScene), .dismiss])
        guard case .running(let guest) = state else { Issue.record("ownership dropped: \(state)"); return }
        #expect(guest.requested == Self.noScene && !guest.shown)
    }

    @Test func theExitThatFollowsASceneTimeoutIsNotRecordedAgain() {
        let (state, effects) = run(from: .preparing(build: 1), [
            .controllerReady(build: 1), .firstSceneTimedOut(build: 1), .exited(build: 1),
        ])
        #expect(state == .exited(build: 1, Self.noScene))
        #expect(effects.filter { if case .recordExit = $0 { true } else { false } }.count == 1)
    }

    @Test func aSceneTimeoutIsIgnoredOnceTheSceneShowedOrForAnotherBuild() {
        let running = running(1)
        #expect(S.reduce(running, .firstSceneTimedOut(build: 1)).1.isEmpty)
        let waiting = S.reduce(.preparing(build: 2), .controllerReady(build: 2)).0
        #expect(S.reduce(waiting, .firstSceneTimedOut(build: 1)).1.isEmpty)
    }

    @Test func rebuildingAfterASceneTimeoutDoesNotRecordTheOldGuestAgain() {
        let (_, effects) = run(from: .preparing(build: 1), [
            .controllerReady(build: 1), .firstSceneTimedOut(build: 1), .launchRequested(build: 2),
        ])
        #expect(effects.filter { if case .recordExit = $0 { true } else { false } }.count == 1)
    }

    @Test func aTimeoutBeforeStartThenANewLaunchProceedsWithoutWaiting() {
        // Used to leave the session running with a request set: every later launch waited for an exit that
        // never came, then failed with "previous app did not exit".
        let (state, effects) = run(from: .preparing(build: 1), [
            .controllerReady(build: 1), .firstSceneTimedOut(build: 1), .launchRequested(build: 2),
        ])
        #expect(state == .preparing(build: 2))
        #expect(effects.filter { $0 == .terminateCurrent }.count == 1)
    }

    @Test func aTimeoutBeforeStartEndsTheGuestAtOnce() {
        let (state, effects) = run(from: .preparing(build: 1), [.controllerReady(build: 1), .firstSceneTimedOut(build: 1)])
        #expect(state == .exited(build: 1, Self.noScene))
        #expect(effects == [.present, .terminateCurrent, .recordExit(build: 1, Self.noScene), .dismiss])
    }

    @Test func aLateStartWithNoOwningGuestIsAStray() {
        #expect(S.reduce(.idle, .started(build: 4)).1 == [.terminateStray(build: 4)])
        #expect(S.reduce(.exited(build: 4, .stopped), .started(build: 4)).1 == [.terminateStray(build: 4)])
    }

    @Test func staleEventsFromAnOlderBuildAreIgnored() {
        let state = running(2)
        #expect(S.reduce(state, .exited(build: 1)).0 == state)
        #expect(S.reduce(state, .failed(build: 1, "old")).0 == state)
        #expect(S.reduce(state, .firstScene(build: 1)).1.isEmpty)
    }

    @Test func aNewLaunchAfterAnExitStartsCleanWithoutTerminating() {
        let (state, effects) = run(from: .exited(build: 1, .crashed(lastError: nil)), [.launchRequested(build: 2)])
        #expect(state == .preparing(build: 2))
        #expect(effects.isEmpty)
    }
}

private extension GuestSession.State {
    func with(shown: Bool) -> Self {
        guard case .running(var guest) = self else { return self }
        guest.shown = shown
        return .running(guest)
    }
}
