import Foundation

/// Waits for a terminated guest to be confirmed gone: SIGTERM's window, then one SIGKILL, then a second
/// capped window. A SIGKILL is a request, not an exit, so it never counts as confirmation by itself.
public enum TerminationWait {
    public enum Result: Equatable, Sendable { case confirmed, timedOut }

    /// `tick` is one poll interval's sleep; injected so tests count ticks instead of waiting.
    @MainActor
    public static func run(terminateTicks: Int, killTicks: Int,
                           isConfirmed: @MainActor () -> Bool, kill: @MainActor () -> Void,
                           tick: @MainActor () async -> Void) async -> Result {
        if isConfirmed() { return .confirmed }
        for _ in 0..<terminateTicks {
            await tick()
            if isConfirmed() { return .confirmed }
        }
        kill()
        for _ in 0..<killTicks {
            await tick()
            if isConfirmed() { return .confirmed }
        }
        return .timedOut
    }
}
