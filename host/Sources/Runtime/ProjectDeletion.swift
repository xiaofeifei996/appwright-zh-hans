import EditRunKit
import Foundation
import os

/// Deleting a project: the installed app and its data container go first, then the project. If the uninstall fails
/// (or is refused because a launch is in flight) the project stays, so the app can still be reached and the delete
/// retried. Once the project is gone, its pending notifications (P-12) are removed, best effort: that never blocks or
/// fails the delete. Shared by the project list and the `-home-e2e` scenario.
enum ProjectDeletion {
    private static let log = Logger(subsystem: "studio.blackpaw.appwright", category: "notifications")

    @MainActor
    static func delete(projectID: UUID, store: ProjectStore, launcher: GuestLauncher) async throws {
        let project = try store.load(projectID)
        try await launcher.removeInstalled(bundleId: project.bundleID, projectID: project.id)
        try store.delete(projectID)
        ExportCache.remove(projectID: project.id, in: ExportModel.exportsDirectory)
        if let notifications = launcher.notifications {
            await notifications.removeAll(projectID: project.id)
            log.notice("removed pending notifications of a deleted project")
        }
    }
}
