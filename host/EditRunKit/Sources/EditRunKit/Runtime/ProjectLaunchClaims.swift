import Foundation

/// Which projects have a launch in flight and which are being removed, so a removal never deletes the bundle a
/// launch is about to run (and a launch never starts on a bundle that is going away).
///
/// A launch is registered the moment it is requested, before it waits for the previous guest, so a request that is
/// still queued counts. A removal is counted, not flagged: two overlapping removals of one project end together.
public struct ProjectLaunchClaims: Equatable, Sendable {
    private var pending: [Int: UUID] = [:]
    private var removals: [UUID: Int] = [:]

    public init() {}

    public mutating func request(generation: Int, projectID: UUID) { pending[generation] = projectID }
    public mutating func finish(generation: Int) { pending[generation] = nil }
    public func hasPendingLaunch(for projectID: UUID) -> Bool { pending.values.contains(projectID) }

    public mutating func beginRemoval(of projectID: UUID) { removals[projectID, default: 0] += 1 }

    public mutating func endRemoval(of projectID: UUID) {
        guard let count = removals[projectID] else { return }
        removals[projectID] = count > 1 ? count - 1 : nil
    }

    public func isRemoving(_ projectID: UUID) -> Bool { removals[projectID] != nil }
}
