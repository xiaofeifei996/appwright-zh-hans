import Foundation

/// Which successful builds may still be launched in the embedded runtime, by build number. Each agent request launches
/// exactly the build it made: another project's build in between neither replaces nor invalidates it, and a build
/// is launched at most once. Only the most recent `limit` successes are remembered.
public struct BuildLaunchLedger: Equatable, Sendable {
    public static let defaultLimit = 16

    private var pending: [Int] = []
    private let limit: Int

    public init(limit: Int = BuildLaunchLedger.defaultLimit) { self.limit = max(limit, 1) }

    /// Call for every build that succeeded.
    public mutating func recordSuccess(_ buildID: Int) {
        pending.removeAll { $0 == buildID }
        pending.append(buildID)
        if pending.count > limit { pending.removeFirst(pending.count - limit) }
    }

    public func isPending(_ buildID: Int) -> Bool { pending.contains(buildID) }

    /// True exactly once for a recorded build; false for an unknown or already launched one.
    public mutating func consume(_ buildID: Int) -> Bool {
        guard let index = pending.firstIndex(of: buildID) else { return false }
        pending.remove(at: index)
        return true
    }
}
