import EditRunKit
import os

/// One compiler/linker run at a time per process: the in-process frontend and lld share global
/// state, so the Lab/Gate 0 runner and `BuildService` both go through this. Never queues.
enum ToolchainLock {
    private static let held = OSAllocatedUnfairLock(initialState: false)
    private static let changeHandler = OSAllocatedUnfairLock<(@Sendable (_ held: Bool) -> Void)?>(initialState: nil)

    /// Runs `handler` each time a run takes (true) or lets go of (false) the lock: the iOS SDK screen
    /// turns Delete off while a build runs, and empties the SDK trash afterwards.
    static func onChange(_ handler: @escaping @Sendable (_ held: Bool) -> Void) { changeHandler.withLock { $0 = handler } }

    /// The SDK installer's view of the lock: a delete holds it, so no build starts halfway through.
    static let gate = ToolchainGate(isBusy: { isHeld }, runExclusive: { body in withLock(body) != nil })

    /// Whether a compile or link is running now (the SDK installer waits to delete a replaced SDK).
    static var isHeld: Bool { held.withLock { $0 } }

    /// Runs `body` while holding the lock; nil (without running it) when another run holds it.
    static func withLock<T>(_ body: () -> T) -> T? {
        let acquired = held.withLock { isHeld -> Bool in
            if isHeld { return false }
            isHeld = true
            return true
        }
        guard acquired else { return nil }
        changeHandler.withLock { $0 }?(true)
        defer {
            held.withLock { $0 = false }
            changeHandler.withLock { $0 }?(false)
        }
        return body()
    }
}
