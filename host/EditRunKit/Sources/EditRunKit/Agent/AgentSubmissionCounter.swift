import Foundation

/// Hands out the number that makes each continued-processing task identifier unique. The system lets an identifier be
/// registered once per process, so the numbers must never repeat across coordinators or requests: the live default is
/// one process-wide instance.
public final class AgentSubmissionCounter: @unchecked Sendable {
    public static let shared = AgentSubmissionCounter()

    private let lock = NSLock()
    private var last = 0

    public init() {}

    /// The next number, starting at 1.
    public func next() -> Int {
        lock.withLock { last += 1; return last }
    }
}
