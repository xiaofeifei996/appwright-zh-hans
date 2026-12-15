import Foundation

/// Decides when `setTaskCompleted` is called on a continued-processing task, which must happen exactly once even
/// though completion can be requested before the system has handed over the task, and an expiry can race a completion.
/// Each method returns what the caller must do now; thread-safe, because the system calls from its own queue.
public final class ContinuedTaskLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var isAttached = false
    private var isFinished = false
    /// Success of a completion requested before the task arrived.
    private var early: Bool?

    public init() {}

    /// The system handed over the task. Non-nil means finish it now with that success: it was completed early.
    public func attach() -> Bool? {
        lock.withLock {
            isAttached = true
            guard let success = early, !isFinished else { return nil }
            isFinished = true
            return success
        }
    }

    /// The request is done with the task. Non-nil means finish it now with that success; nil means nothing to do now
    /// (already finished, or it arrives later and `attach` will say so).
    public func complete(success: Bool) -> Bool? {
        lock.withLock {
            guard !isFinished else { return nil }
            guard isAttached else {
                if early == nil { early = success }
                return nil
            }
            isFinished = true
            return success
        }
    }

    /// The system ended the task. True means finish it as failed now (nothing finished it yet).
    public func expire() -> Bool {
        lock.withLock {
            guard isAttached, !isFinished else { return false }
            isFinished = true
            return true
        }
    }
}
