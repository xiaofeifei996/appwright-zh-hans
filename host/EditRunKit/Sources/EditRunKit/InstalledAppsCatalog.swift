import Foundation

/// One tile on the Apps home screen: a project whose guest is installed.
public struct HomeApp: Equatable, Sendable, Identifiable {
    public let project: Project
    public let app: InstalledApp
    public let lastLaunch: Date?
    public var id: UUID { project.id }
}

public enum InstalledAppsCatalog {
    /// Projects joined with installed bundles by bundle ID; projects that were never installed are dropped.
    /// Order: last launch (newest first, never-launched last), then install time (newest first), then name.
    public static func list(projects: [Project], installed: [String: InstalledApp],
                            lastLaunch: (UUID) -> Date?) -> [HomeApp] {
        projects
            .compactMap { project in
                installed[project.bundleID].map { HomeApp(project: project, app: $0, lastLaunch: lastLaunch(project.id)) }
            }
            .sorted(by: isOrderedBefore)
    }

    private static func isOrderedBefore(_ a: HomeApp, _ b: HomeApp) -> Bool {
        let (la, lb) = (a.lastLaunch ?? .distantPast, b.lastLaunch ?? .distantPast)
        if la != lb { return la > lb }
        if a.app.installedAt != b.app.installedAt { return a.app.installedAt > b.app.installedAt }
        let byName = a.project.name.localizedCaseInsensitiveCompare(b.project.name)
        if byName != .orderedSame { return byName == .orderedAscending }
        return a.project.id.uuidString < b.project.id.uuidString
    }
}
