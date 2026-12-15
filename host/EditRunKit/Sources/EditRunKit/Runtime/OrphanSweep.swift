import Foundation

public struct SweepReport: Equatable, Sendable, Codable {
    /// False when the sweep refused to run because a project manifest couldn't be read.
    public let didRun: Bool
    /// Bundles fully uninstalled.
    public let removedBundleIDs: [String]
    /// Data container folders deleted along with them.
    public let removedContainers: Int
    /// Bundles whose uninstall threw (the sweep carries on with the rest).
    public let failedBundleIDs: [String]

    static let notRun = SweepReport(didRun: false, removedBundleIDs: [], removedContainers: 0, failedBundleIDs: [])
}

/// Removes installed project apps whose project no longer exists (left behind by deletions that predate
/// project-delete cleaning up its install). Lab and spike guests share `Documents/Applications` and are never touched.
public enum OrphanSweep {
    /// Refuses to run (`didRun == false`) unless `listing` is complete: if the projects folder couldn't be read or is
    /// absent while project apps exist, or any project directory had an unreadable manifest, a real app could look
    /// like an orphan.
    public static func run(installer: GuestInstaller, listing: ProjectListing) -> SweepReport {
        guard listing.readError == nil, listing.skipped.isEmpty else { return .notRun }
        let known = Set(listing.projects.map(\.bundleID))
        let candidates = installer.installedBundleIDs().filter(isProjectBundleID)
        // No projects folder yet project apps are installed: every app would look orphaned. Treat that as "can't tell".
        if listing.isRootMissing, !candidates.isEmpty { return .notRun }
        let orphans = candidates.filter { !known.contains($0) }

        var removed: [String] = []
        var failed: [String] = []
        var containers = 0
        for bundleId in orphans {
            do {
                let report = try installer.uninstall(bundleId: bundleId)
                guard report.removedApp else { continue }
                removed.append(bundleId)
                containers += report.removedDataUUIDs.count
            } catch {
                failed.append(bundleId)
            }
        }
        return SweepReport(didRun: true, removedBundleIDs: removed, removedContainers: containers, failedBundleIDs: failed)
    }

    /// `studio.blackpaw.guest.p` followed by exactly 8 lowercase hex characters (what `ProjectStore.create` mints).
    static func isProjectBundleID(_ bundleId: String) -> Bool {
        guard bundleId.hasPrefix(ProjectStore.bundlePrefix) else { return false }
        let suffix = bundleId.dropFirst(ProjectStore.bundlePrefix.count)
        return suffix.count == 8 && suffix.allSatisfy { $0.isASCII && ($0.isNumber || ("a"..."f").contains($0)) }
    }
}
