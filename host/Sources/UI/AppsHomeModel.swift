import EditRunKit
import Foundation
import Observation

/// What the Apps tab shows and does: the installed apps (projects joined with installed bundles, most recently
/// launched first), launching one, removing one and changing its icon. Selection logic is `InstalledAppsCatalog`.
@MainActor @Observable
final class AppsHomeModel {
    private(set) var apps: [HomeApp] = []
    /// False until the first `reload`, so the empty state doesn't flash while the list is being read.
    private(set) var isLoaded = false
    /// The app whose launch is in flight (installing nothing, but signing and starting can take seconds).
    private(set) var launchingProjectID: UUID?
    var errorMessage: String?

    @ObservationIgnored private let store: ProjectStore
    @ObservationIgnored private let installer: GuestInstaller
    @ObservationIgnored private let launcher: GuestLauncher

    init(store: ProjectStore, installRoot: URL, launcher: GuestLauncher) {
        self.store = store
        self.installer = GuestInstaller(root: installRoot)
        self.launcher = launcher
    }

    func reload() {
        let installed = installer.installedBundleIDs().reduce(into: [String: InstalledApp]()) { result, id in
            if let app = try? installer.installed(bundleId: id) { result[id] = app }
        }
        apps = InstalledAppsCatalog.list(projects: store.list().projects, installed: installed,
                                         lastLaunch: { [store] in store.lastLaunch($0) })
        isLoaded = true
    }

    /// Tap: bring a running app back, otherwise launch it. `tappedAt` starts the tap → first-scene timing.
    func open(_ app: HomeApp, tappedAt: ContinuousClock.Instant = .now) async {
        if launcher.runningProjectID == app.id { launcher.show(); return }
        guard launchingProjectID == nil else { return }
        launchingProjectID = app.id
        defer { launchingProjectID = nil }
        await launcher.openInstalled(bundleId: app.project.bundleID, projectID: app.id, requestedAt: tappedAt)
        reload()
    }

    func remove(_ app: HomeApp) async {
        do {
            try await launcher.removeInstalled(bundleId: app.project.bundleID, projectID: app.id)
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
    }

    func setIcon(_ icon: AppIcon, for app: HomeApp) {
        do {
            _ = try store.setIcon(app.id, icon)
        } catch {
            errorMessage = error.localizedDescription
        }
        reload()
    }
}
