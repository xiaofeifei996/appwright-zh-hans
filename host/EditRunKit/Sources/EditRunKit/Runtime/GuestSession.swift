import Foundation

/// Pure reducer for the single running guest: launch, Back/Show, Stop, replace and exit.
///
/// Every event that concerns a particular guest carries its build number. Events for any build other than
/// the current one are dropped: a replaced guest's exit callback can arrive after its successor started.
///
/// An exit's reason comes from the request that caused it (Stop, replace), never from how the process died:
/// the extension reports no exit status (`GuestEvent.exited`), so an exit nobody asked for is a crash. The
/// first request wins: Stop followed by Rebuild is `.stopped`.
///
/// Ownership: a guest process belongs to the session until its exit (or failure) is confirmed. Stop and
/// replacement only *request* termination of a guest that started, so its exit is waited for. A guest that
/// never started has no exit to wait for: it ends at once, and a `.started` that arrives afterwards is a stray
/// the launcher terminates through its own controller (`terminateStray`).
public enum GuestSession {
    public enum ExitReason: Equatable, Sendable {
        case stopped
        case crashed(lastError: String?)
        case replaced
        case launchFailed(String)
    }

    public struct Running: Equatable, Sendable {
        public var build: Int
        /// Whether the guest is on screen (false after Back or Stop).
        public var shown: Bool
        /// The extension reported the guest process started. Tracking only: presentation doesn't wait for it.
        public var hasStarted: Bool
        public var hasShownScene: Bool
        /// Set by the first Stop or replace, so the exit that follows has that reason.
        public var requested: ExitReason?
        /// The last `.failed` message after the first scene; reported if the guest then dies.
        public var lastFailure: String?
        /// The exit reason is already recorded (replace, scene timeout): the confirmed exit must not record it again.
        public var recorded = false
    }

    public enum State: Equatable, Sendable {
        case idle
        /// Building, installing and signing; there is no controller or guest process yet.
        case preparing(build: Int)
        case running(Running)
        /// A replacement is waiting for `old` to be confirmed gone. `next` is nil after a timed-out wait.
        case replacing(old: Running, next: Int?)
        case exited(build: Int, ExitReason)
    }

    public enum Event: Equatable, Sendable {
        case launchRequested(build: Int)
        /// `runtime.launch` returned the guest's controller. Present it now: its view loading is what starts
        /// the extension request, so `.started` can't come first.
        case controllerReady(build: Int)
        case started(build: Int)
        case firstScene(build: Int)
        case failed(build: Int, String)
        case exited(build: Int)
        case stopRequested
        case backRequested
        case showRequested
        /// The wait for a replaced guest's exit ran out.
        case terminationTimedOut
        /// The guest's first scene never appeared within the launcher's cap.
        case firstSceneTimedOut(build: Int)
    }

    public enum Effect: Equatable, Sendable {
        case terminateCurrent
        /// A guest this session no longer owns reported it started (after Stop, a timeout or a replacement): the
        /// launcher terminates it through its own controller.
        case terminateStray(build: Int)
        case present
        case dismiss
        case recordLaunched(build: Int)
        case recordExit(build: Int, ExitReason)
    }

    public static func reduce(_ state: State, _ event: Event) -> (State, [Effect]) {
        switch event {
        case .launchRequested(let build): launch(state, build)
        case .controllerReady(let build): controllerReady(state, build)
        case .started(let build): started(state, build)
        case .firstScene(let build): firstScene(state, build)
        case .failed(let build, let message): failed(state, build, message)
        case .exited(let build): exited(state, build)
        case .stopRequested: stop(state)
        case .backRequested: setShown(state, false)
        case .showRequested: setShown(state, true)
        case .terminationTimedOut: timedOut(state)
        case .firstSceneTimedOut(let build): sceneTimedOut(state, build)
        }
    }

    private static func launch(_ state: State, _ build: Int) -> (State, [Effect]) {
        switch state {
        case .idle, .exited:
            return (.preparing(build: build), [])
        case .preparing(let old):
            // Nothing to terminate: the abandoned preparation never started a guest.
            return (.preparing(build: build), [.recordExit(build: old, .replaced)])
        case .running(var guest):
            let reason = guest.requested ?? .replaced
            let effects: [Effect] = [.terminateCurrent]
                + (guest.recorded ? [] : [.recordExit(build: guest.build, reason)])
                + (guest.shown ? [.dismiss] : [])
            // Never started: there is no exit to wait for, and the wait would never end. A start that still
            // arrives is a stray (see `started`).
            if !guest.hasStarted { return (.preparing(build: build), effects) }
            guest.requested = reason
            guest.recorded = true
            guest.shown = false
            return (.replacing(old: guest, next: build), effects)
        case .replacing(let old, let next):
            // Retarget the wait; after a timeout, ask the old guest to go again.
            return (.replacing(old: old, next: build), next == nil ? [.terminateCurrent] : [])
        }
    }

    private static func controllerReady(_ state: State, _ build: Int) -> (State, [Effect]) {
        guard case .preparing(build) = state else { return (state, []) }
        let guest = Running(build: build, shown: true, hasStarted: false, hasShownScene: false,
                            requested: nil, lastFailure: nil)
        return (.running(guest), [.present])
    }

    private static func started(_ state: State, _ build: Int) -> (State, [Effect]) {
        switch state {
        case .running(var guest) where guest.build == build:
            guest.hasStarted = true
            // Stop's SIGTERM can land before there is a process to kill; finish the job now.
            return (.running(guest), guest.requested == nil ? [] : [.terminateCurrent])
        case .replacing(var old, let next) where old.build == build:
            old.hasStarted = true
            return (.replacing(old: old, next: next), [.terminateCurrent])
        case .preparing(build):
            return (state, [])
        default:
            // A guest nobody owns any more (stopped, timed out or replaced before it started).
            return (state, [.terminateStray(build: build)])
        }
    }

    private static func firstScene(_ state: State, _ build: Int) -> (State, [Effect]) {
        guard case .running(var guest) = state, guest.build == build, !guest.hasShownScene,
              guest.requested == nil else { return (state, []) }
        guest.hasShownScene = true
        return (.running(guest), [.recordLaunched(build: build)])
    }

    private static func failed(_ state: State, _ build: Int, _ message: String) -> (State, [Effect]) {
        switch state {
        case .preparing(build):
            return finish(build, .launchFailed(message), wasShown: false)
        case .running(var guest) where guest.build == build:
            if let requested = guest.requested {
                return finish(build, requested, wasShown: guest.shown, recorded: guest.recorded)
            }
            if guest.hasShownScene {
                guest.lastFailure = message
                return (.running(guest), [])
            }
            return finish(build, .launchFailed(message), wasShown: guest.shown)
        case .replacing(let old, let next) where old.build == build:
            return (confirmed(old, next), [])
        default:
            return (state, [])
        }
    }

    private static func exited(_ state: State, _ build: Int) -> (State, [Effect]) {
        switch state {
        case .preparing(build):
            return finish(build, .launchFailed("The app exited before it started."), wasShown: false)
        case .running(let guest) where guest.build == build:
            let reason = guest.requested ?? .crashed(lastError: guest.lastFailure)
            return finish(build, reason, wasShown: guest.shown, recorded: guest.recorded)
        case .replacing(let old, let next) where old.build == build:
            return (confirmed(old, next), [])
        default:
            return (state, [])
        }
    }

    /// The replaced guest is confirmed gone. Its reason was recorded when the replacement was requested.
    private static func confirmed(_ old: Running, _ next: Int?) -> State {
        if let next { return .preparing(build: next) }
        return .exited(build: old.build, old.requested ?? .replaced)
    }

    private static func sceneTimedOut(_ state: State, _ build: Int) -> (State, [Effect]) {
        guard case .running(var guest) = state, guest.build == build, !guest.hasShownScene,
              guest.requested == nil else { return (state, []) }
        let reason = ExitReason.launchFailed("The app didn't show a scene.")
        let effects: [Effect] = [.terminateCurrent, .recordExit(build: build, reason)] + (guest.shown ? [.dismiss] : [])
        // Never started: nothing will confirm an exit, so end it here; a late start is a stray.
        if !guest.hasStarted { return (.exited(build: build, reason), effects) }
        guest.requested = reason
        guest.recorded = true
        guest.shown = false
        return (.running(guest), effects)
    }

    private static func timedOut(_ state: State) -> (State, [Effect]) {
        guard case .replacing(let old, _) = state else { return (state, []) }
        return (.replacing(old: old, next: nil), [])
    }

    private static func stop(_ state: State) -> (State, [Effect]) {
        switch state {
        case .preparing(let build):
            return (.exited(build: build, .stopped), [.recordExit(build: build, .stopped)])
        case .running(var guest) where guest.requested == nil:
            // Hide at once: the exit callback may take a moment (or never fire while off screen).
            let wasShown = guest.shown
            // Never started: no process to wait for. A start that still arrives is a stray (see `started`).
            if !guest.hasStarted {
                return (.exited(build: guest.build, .stopped),
                        [.terminateCurrent, .recordExit(build: guest.build, .stopped)] + (wasShown ? [.dismiss] : []))
            }
            guest.requested = .stopped
            guest.shown = false
            return (.running(guest), [.terminateCurrent] + (wasShown ? [.dismiss] : []))
        default:
            return (state, [])
        }
    }

    private static func setShown(_ state: State, _ shown: Bool) -> (State, [Effect]) {
        guard case .running(var guest) = state, guest.shown != shown else { return (state, []) }
        guest.shown = shown
        return (.running(guest), [shown ? .present : .dismiss])
    }

    private static func finish(_ build: Int, _ reason: ExitReason, wasShown: Bool,
                               recorded: Bool = false) -> (State, [Effect]) {
        (.exited(build: build, reason),
         (recorded ? [] : [.recordExit(build: build, reason)]) + (wasShown ? [.dismiss] : []))
    }
}
