import Foundation

/// Gives the guest a short grace period to finish writing its screenshot. The guest's clock starts when its bootstrap
/// reads the launch request, which is later than the host's, so the file can land just after the watch window ends.
public enum ShotAwaiter {
    /// How long past the window to keep looking. A slower launch gets the missing-screenshot text, not a hang.
    public static let graceMs = 750
    public static let pollMs = 50

    /// True when the shot is there. `isAlive` stops the wait early for an app that has exited (it can write nothing
    /// more), and `tick` is one poll interval's sleep, injected so tests count ticks instead of waiting.
    @MainActor
    public static func wait(graceMs: Int = ShotAwaiter.graceMs, pollMs: Int = ShotAwaiter.pollMs,
                            isAlive: @MainActor () -> Bool, hasShot: @MainActor () -> Bool,
                            tick: @MainActor () async -> Void) async -> Bool {
        if hasShot() { return true }
        for _ in 0..<(max(graceMs, 0) / max(pollMs, 1)) {
            guard isAlive() else { return hasShot() }
            await tick()
            if hasShot() { return true }
        }
        return false
    }
}
