import Testing
import Foundation
@testable import EditRunKit

@Suite struct OrphanSweepTests {
    let fm = FileManager.default
    let sandbox: URL
    let docs: URL
    let installer: GuestInstaller

    init() throws {
        sandbox = fm.temporaryDirectory.appendingPathComponent("OrphanSweepTests-\(UUID().uuidString)")
        docs = sandbox.appendingPathComponent("Documents")
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        installer = GuestInstaller(root: docs)
    }

    @discardableResult
    func install(_ bundleId: String) throws -> InstalledGuest {
        let app = sandbox.appendingPathComponent("build-\(UUID().uuidString)/Hello.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("bin".utf8).write(to: app.appendingPathComponent("Hello"))
        let guest = try installer.install(app: app, bundleId: bundleId)
        try Data("data".utf8).write(to: docs.appendingPathComponent("Data/Application/\(guest.dataUUID)/state"))
        return guest
    }

    func project(_ bundleID: String) -> Project {
        Project(id: UUID(), name: "P", displayName: "P", bundleID: bundleID, fileOrder: [])
    }

    func hasApp(_ bundleId: String) -> Bool {
        fm.fileExists(atPath: docs.appendingPathComponent("Applications/\(bundleId).app").path)
    }

    @Test func removesOnlyProjectPatternBundlesThatMatchNoProject() throws {
        let kept = try install("studio.blackpaw.guest.pa1b2c3d4")
        let orphan = try install("studio.blackpaw.guest.pdeadbeef")
        let report = OrphanSweep.run(installer: installer,
                                     listing: ProjectListing(projects: [project("studio.blackpaw.guest.pa1b2c3d4")]))
        #expect(hasApp("studio.blackpaw.guest.pa1b2c3d4"))
        #expect(!hasApp("studio.blackpaw.guest.pdeadbeef"))
        #expect(fm.fileExists(atPath: docs.appendingPathComponent("Data/Application/\(kept.dataUUID)/state").path))
        #expect(!fm.fileExists(atPath: docs.appendingPathComponent("Data/Application/\(orphan.dataUUID)").path))
        #expect(report.removedBundleIDs == ["studio.blackpaw.guest.pdeadbeef"])
    }

    @Test(arguments: [
        "studio.blackpaw.guest.hello", "studio.blackpaw.guest.hello.b3", "studio.blackpaw.guest.spike2a",
        "studio.blackpaw.guest.pABCDEF12",      // upper-case hex isn't a project ID
        "studio.blackpaw.guest.p1234567",       // 7 hex
        "studio.blackpaw.guest.p123456789",     // 9 hex
        "studio.blackpaw.guest.pzzzzzzzz",      // not hex
        "studio.blackpaw.guest.pa1b2c3d4.b3",   // suffix after the project ID
        "com.example.other",
    ])
    func leavesEveryNonProjectBundleAlone(_ bundleId: String) throws {
        try install(bundleId)
        let report = OrphanSweep.run(installer: installer, listing: ProjectListing())
        #expect(hasApp(bundleId))
        #expect(report.removedBundleIDs.isEmpty)
    }

    @Test func doesNothingWhenAnyManifestWasSkipped() throws {
        try install("studio.blackpaw.guest.pdeadbeef")
        let report = OrphanSweep.run(
            installer: installer,
            listing: ProjectListing(skipped: [sandbox.appendingPathComponent("Projects/corrupt")]))
        #expect(hasApp("studio.blackpaw.guest.pdeadbeef"))
        #expect(report.didRun == false)
        #expect(report.removedBundleIDs.isEmpty)
    }

    @Test func doesNothingWhenTheProjectsFolderCouldNotBeRead() throws {
        try install("studio.blackpaw.guest.pdeadbeef")
        let unreadable = NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)
        let report = OrphanSweep.run(installer: installer, listing: ProjectListing(readError: unreadable))
        #expect(hasApp("studio.blackpaw.guest.pdeadbeef"))
        #expect(report.didRun == false)
        #expect(report.removedBundleIDs.isEmpty)
    }

    @Test func doesNothingWhenTheProjectsFolderIsAbsentButProjectAppsExist() throws {
        try install("studio.blackpaw.guest.pdeadbeef")
        let report = OrphanSweep.run(installer: installer, listing: ProjectListing(isRootMissing: true))
        #expect(hasApp("studio.blackpaw.guest.pdeadbeef"))
        #expect(report.didRun == false)
        #expect(report.removedBundleIDs.isEmpty)
    }

    @Test func anAbsentProjectsFolderWithNoProjectAppsIsAnEmptySweep() throws {
        try install("studio.blackpaw.guest.hello")   // a lab guest isn't a project app
        let report = OrphanSweep.run(installer: installer, listing: ProjectListing(isRootMissing: true))
        #expect(hasApp("studio.blackpaw.guest.hello"))
        #expect(report.didRun && report.removedBundleIDs.isEmpty)
    }

    @Test func reportCountsAppsAndContainers() throws {
        try install("studio.blackpaw.guest.p00000001")
        let second = try install("studio.blackpaw.guest.p00000002")
        // A second container for one of them.
        let extra = UUID().uuidString
        try fm.createDirectory(at: docs.appendingPathComponent("Data/Application/\(extra)"), withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(
            fromPropertyList: ["LCDataUUID": second.dataUUID,
                               "LCContainers": [["folderName": second.dataUUID], ["folderName": extra]]],
            format: .binary, options: 0)
        try info.write(to: second.appURL.appendingPathComponent("LCAppInfo.plist"))

        let report = OrphanSweep.run(installer: installer, listing: ProjectListing())
        #expect(report.didRun)
        #expect(report.removedBundleIDs == ["studio.blackpaw.guest.p00000001", "studio.blackpaw.guest.p00000002"])
        #expect(report.removedContainers == 3)
        #expect(report.failedBundleIDs.isEmpty)
    }

    @Test func oneFailureDoesNotStopTheRestAndIsReported() throws {
        try install("studio.blackpaw.guest.p00000001")
        try install("studio.blackpaw.guest.p00000002")
        // Read-only Data/Application: each uninstall removes its app, then fails on the container.
        let dataRoot = docs.appendingPathComponent("Data/Application")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dataRoot.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dataRoot.path) }

        let report = OrphanSweep.run(installer: installer, listing: ProjectListing())
        #expect(!hasApp("studio.blackpaw.guest.p00000001") && !hasApp("studio.blackpaw.guest.p00000002"))
        #expect(report.failedBundleIDs == ["studio.blackpaw.guest.p00000001", "studio.blackpaw.guest.p00000002"])
        #expect(report.removedBundleIDs.isEmpty)
    }
}

@Suite struct SweepReportCodingTests {
    @Test func encodesTheCountsShareAllRunsCarriesIntoResults() throws {
        let report = SweepReport(didRun: true, removedBundleIDs: ["a", "b"], removedContainers: 3, failedBundleIDs: ["c"])
        let object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any])
        #expect(object["didRun"] as? Bool == true)
        #expect(object["removedBundleIDs"] as? [String] == ["a", "b"])
        #expect(object["removedContainers"] as? Int == 3)
        #expect(object["failedBundleIDs"] as? [String] == ["c"])
    }
}
