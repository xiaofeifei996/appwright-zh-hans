import Testing
import Foundation
@testable import EditRunKit

@Suite struct InstalledAppsCatalogTests {
    func project(_ name: String, bundle: String) -> Project {
        Project(id: UUID(), name: name, displayName: name, bundleID: bundle, fileOrder: [])
    }

    func app(_ bundle: String, installedAt: TimeInterval = 0) -> InstalledApp {
        InstalledApp(guest: InstalledGuest(appURL: URL(fileURLWithPath: "/Applications/\(bundle).app"),
                                           dataUUID: UUID().uuidString),
                     executable: "App", buildNumber: 1, installedAt: Date(timeIntervalSince1970: installedAt))
    }

    func date(_ t: TimeInterval) -> Date { Date(timeIntervalSince1970: t) }

    @Test func joinsProjectsWithInstalledBundlesAndDropsTheRest() {
        let a = project("A", bundle: "b.a"), b = project("B", bundle: "b.b"), c = project("C", bundle: "b.c")
        let list = InstalledAppsCatalog.list(projects: [a, b, c],
                                             installed: ["b.a": app("b.a"), "b.c": app("b.c"), "b.orphan": app("b.orphan")],
                                             lastLaunch: { _ in nil })
        #expect(Set(list.map(\.project.id)) == [a.id, c.id])
        #expect(list.first { $0.project.id == a.id }?.app.guest.appURL.lastPathComponent == "b.a.app")
    }

    @Test func ordersMostRecentlyLaunchedFirst() {
        let a = project("A", bundle: "b.a"), b = project("B", bundle: "b.b"), c = project("C", bundle: "b.c")
        let launches = [a.id: date(100), b.id: date(300), c.id: date(200)]
        let list = InstalledAppsCatalog.list(projects: [a, b, c],
                                             installed: ["b.a": app("b.a"), "b.b": app("b.b"), "b.c": app("b.c")],
                                             lastLaunch: { launches[$0] })
        #expect(list.map(\.project.name) == ["B", "C", "A"])
        #expect(list.first?.lastLaunch == date(300))
    }

    @Test func neverLaunchedAppsFollowLaunchedOnesThenNewestInstallThenName() {
        let launched = project("Zed", bundle: "b.z")
        let newer = project("Newer", bundle: "b.n"), older = project("Older", bundle: "b.o")
        let tieB = project("beta", bundle: "b.tb"), tieA = project("Alpha", bundle: "b.ta")
        let list = InstalledAppsCatalog.list(
            projects: [older, newer, launched, tieB, tieA],
            installed: ["b.z": app("b.z", installedAt: 1), "b.n": app("b.n", installedAt: 50),
                        "b.o": app("b.o", installedAt: 10),
                        "b.tb": app("b.tb", installedAt: 5), "b.ta": app("b.ta", installedAt: 5)],
            lastLaunch: { $0 == launched.id ? Date(timeIntervalSince1970: 1) : nil })
        #expect(list.map(\.project.name) == ["Zed", "Newer", "Older", "Alpha", "beta"])
    }

    @Test func emptyInputsGiveAnEmptyList() {
        #expect(InstalledAppsCatalog.list(projects: [], installed: [:], lastLaunch: { _ in nil }).isEmpty)
        #expect(InstalledAppsCatalog.list(projects: [project("A", bundle: "b.a")], installed: [:], lastLaunch: { _ in nil }).isEmpty)
    }
}
