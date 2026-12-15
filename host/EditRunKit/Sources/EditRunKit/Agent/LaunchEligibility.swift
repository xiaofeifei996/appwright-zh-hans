import Foundation

/// Whether the latest build may still be launched in the embedded runtime. Any new build attempt, including one that
/// ends busy or is refused, invalidates the previous build's eligibility, so a stale build is never launched.
public struct LaunchEligibility: Equatable, Sendable {
    public private(set) var isEligible = false

    public init() {}

    /// Call at the top of every build attempt, before any early return.
    public mutating func attemptStarted() { isEligible = false }

    /// Call when an attempt returns an outcome (busy and failed outcomes pass `succeeded: false`).
    public mutating func attemptFinished(succeeded: Bool) { isEligible = succeeded }

    /// Call once the launch has been performed, so it can't run twice for one build.
    public mutating func consumed() { isEligible = false }
}
