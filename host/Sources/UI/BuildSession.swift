import Foundation
import Observation

/// One finished build in this process, for the status view.
struct BuildRecord: Identifiable, Equatable {
    let id: Int  // 1-based build number in this process
    let projectID: UUID
    let projectName: String
    let finishedAt: Date
    let report: BuildReport
}

/// Builds run since launch. Shared by every screen; owned by the app root.
@MainActor
@Observable
final class BuildSession {
    private(set) var records: [BuildRecord] = []
    /// Bumped whenever a project's persisted `LastBuild` changes, so lists refresh.
    private(set) var lastBuildRevision = 0

    var buildCount: Int { records.count }
    var latest: BuildRecord? { records.last }

    func record(projectID: UUID, projectName: String, report: BuildReport, at date: Date) {
        records.append(BuildRecord(id: records.count + 1, projectID: projectID, projectName: projectName,
                                   finishedAt: date, report: report))
        lastBuildRevision += 1
    }
}
