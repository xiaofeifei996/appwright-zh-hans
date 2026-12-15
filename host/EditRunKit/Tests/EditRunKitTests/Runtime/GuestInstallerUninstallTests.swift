import Testing
import Foundation
@testable import EditRunKit

/// Uninstall deletes user data, so every rule has its own test. The only things it may ever remove are
/// `Applications/<id>.app` and `Data/Application/<uuid>` folders named by that bundle's own LCAppInfo.
@Suite struct GuestInstallerUninstallTests {
    let fm = FileManager.default
    let sandbox: URL
    let docs: URL
    let installer: GuestInstaller

    init() throws {
        sandbox = fm.temporaryDirectory.appendingPathComponent("UninstallTests-\(UUID().uuidString)")
        docs = sandbox.appendingPathComponent("Documents")
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        installer = GuestInstaller(root: docs)
    }

    // MARK: Helpers

    func builtApp() throws -> URL {
        let app = sandbox.appendingPathComponent("build-\(UUID().uuidString)/Hello.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("bin".utf8).write(to: app.appendingPathComponent("Hello"))
        let info: [String: Any] = ["CFBundleExecutable": "Hello"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        return app
    }

    @discardableResult
    func install(_ bundleId: String) throws -> InstalledGuest {
        let guest = try installer.install(app: try builtApp(), bundleId: bundleId)
        try fill(dataDir(guest.dataUUID))
        return guest
    }

    func dataDir(_ uuid: String) -> URL { docs.appendingPathComponent("Data/Application/\(uuid)") }

    func fill(_ dir: URL) throws {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("precious".utf8).write(to: dir.appendingPathComponent("state"))
    }

    func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    func rewriteAppInfo(of guest: InstalledGuest, _ info: [String: Any]) throws {
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            .write(to: guest.appURL.appendingPathComponent("LCAppInfo.plist"))
    }

    // MARK: Happy path

    @Test func removesBundleAndItsContainer() throws {
        let guest = try install("studio.blackpaw.guest.pa1b2c3d4")
        let report = try installer.uninstall(bundleId: "studio.blackpaw.guest.pa1b2c3d4")
        #expect(!exists(guest.appURL))
        #expect(!exists(dataDir(guest.dataUUID)))
        #expect(report.removedApp)
        #expect(report.removedDataUUIDs == [guest.dataUUID])
        #expect(report.skippedContainers.isEmpty)
    }

    @Test func siblingAppAndItsDataSurvive() throws {
        let doomed = try install("studio.blackpaw.guest.pdeadbeef")
        let sibling = try install("studio.blackpaw.guest.pcafef00d")
        _ = try installer.uninstall(bundleId: "studio.blackpaw.guest.pdeadbeef")
        #expect(!exists(doomed.appURL))
        #expect(exists(sibling.appURL))
        #expect(exists(dataDir(sibling.dataUUID).appendingPathComponent("state")))
    }

    @Test func removesEveryContainerListedInLCContainers() throws {
        let guest = try install("studio.blackpaw.guest.pa1b2c3d4")
        let extra = UUID().uuidString
        try fill(dataDir(extra))
        try rewriteAppInfo(of: guest, ["LCDataUUID": guest.dataUUID,
                                       "LCContainers": [["folderName": guest.dataUUID], ["folderName": extra]]])
        let report = try installer.uninstall(bundleId: "studio.blackpaw.guest.pa1b2c3d4")
        #expect(!exists(dataDir(guest.dataUUID)) && !exists(dataDir(extra)))
        #expect(Set(report.removedDataUUIDs) == [guest.dataUUID, extra])
    }

    @Test func uninstallingTwiceOrNeverInstalledIsANoOp() throws {
        let report = try installer.uninstall(bundleId: "studio.blackpaw.guest.pa1b2c3d4")
        #expect(!report.removedApp && report.removedDataUUIDs.isEmpty)
        try install("studio.blackpaw.guest.pa1b2c3d4")
        _ = try installer.uninstall(bundleId: "studio.blackpaw.guest.pa1b2c3d4")
        #expect(!(try installer.uninstall(bundleId: "studio.blackpaw.guest.pa1b2c3d4")).removedApp)
    }

    // MARK: (a) bundle id and app path

    @Test(arguments: ["../evil", "a/b", "..", ".hidden", "", "studio..x/.."])
    func unsafeBundleIdsRemoveNothing(_ bundleId: String) throws {
        let guest = try install("studio.blackpaw.guest.pa1b2c3d4")
        #expect(throws: GuestInstallerError.invalidBundleId) { try installer.uninstall(bundleId: bundleId) }
        #expect(exists(guest.appURL) && exists(dataDir(guest.dataUUID)))
    }

    @Test func symlinkedAppIsRefusedAndNothingBehindItIsTouched() throws {
        let outside = sandbox.appendingPathComponent("outside.app")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let victimData = UUID().uuidString
        try fill(dataDir(victimData))
        try PropertyListSerialization.data(fromPropertyList: ["LCDataUUID": victimData], format: .binary, options: 0)
            .write(to: outside.appendingPathComponent("LCAppInfo.plist"))
        try fm.createDirectory(at: docs.appendingPathComponent("Applications"), withIntermediateDirectories: true)
        let link = docs.appendingPathComponent("Applications/studio.blackpaw.guest.plink0000.app")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)

        #expect(throws: GuestInstallerError.unsafeInstall) { try installer.uninstall(bundleId: "studio.blackpaw.guest.plink0000") }
        #expect(exists(outside.appendingPathComponent("LCAppInfo.plist")))
        #expect(exists(dataDir(victimData).appendingPathComponent("state")))
    }

    // MARK: (b) container names come only from this bundle's LCAppInfo, as UUIDs, as direct children

    @Test func traversalAbsoluteAndNonUUIDContainerNamesAreIgnored() throws {
        let guest = try install("studio.blackpaw.guest.pa1b2c3d4")
        let decoy = sandbox.appendingPathComponent("x")           // what "../../../x" would hit from Data/Application/<u>
        try fill(decoy)
        let absolute = sandbox.appendingPathComponent("absolute-target")
        try fill(absolute)
        let tweaks = docs.appendingPathComponent("Tweaks")
        try fm.createDirectory(at: tweaks, withIntermediateDirectories: true)
        try Data("t".utf8).write(to: tweaks.appendingPathComponent("keep"))
        let names = ["../x", "../../x", "../../../x", absolute.path, "..", ".", "", "Tweaks", "../Tweaks",
                     "\(UUID().uuidString)/../..", "\(guest.dataUUID)/../../..", "not-a-uuid"]
        try rewriteAppInfo(of: guest, ["LCDataUUID": "../../x",
                                       "LCContainers": names.map { ["folderName": $0] }])

        let report = try installer.uninstall(bundleId: "studio.blackpaw.guest.pa1b2c3d4")

        #expect(exists(decoy.appendingPathComponent("state")))
        #expect(exists(absolute.appendingPathComponent("state")))
        #expect(exists(tweaks.appendingPathComponent("keep")))
        #expect(exists(docs.appendingPathComponent("Data/Application")))
        #expect(!exists(guest.appURL))
        #expect(report.removedDataUUIDs.isEmpty)
        #expect(!report.skippedContainers.isEmpty)
    }

    @Test func symlinkedContainerIsNotFollowedOrRemoved() throws {
        let guest = try install("studio.blackpaw.guest.pa1b2c3d4")
        let outside = sandbox.appendingPathComponent("outside-data")
        try fill(outside)
        let linked = UUID().uuidString
        try fm.createSymbolicLink(at: dataDir(linked), withDestinationURL: outside)
        try rewriteAppInfo(of: guest, ["LCDataUUID": linked, "LCContainers": [["folderName": linked]]])

        let report = try installer.uninstall(bundleId: "studio.blackpaw.guest.pa1b2c3d4")

        #expect(exists(outside.appendingPathComponent("state")))
        #expect(report.removedDataUUIDs.isEmpty)
        #expect(report.skippedContainers == [linked])
    }

    // MARK: (c) shared containers

    @Test func containerReferencedByAnotherInstalledAppIsKept() throws {
        let doomed = try install("studio.blackpaw.guest.pdeadbeef")
        let other = try install("studio.blackpaw.guest.pcafef00d")
        // The other app's LCAppInfo points at the doomed app's container (as LCDataUUID).
        try rewriteAppInfo(of: other, ["LCDataUUID": doomed.dataUUID])
        // ... and via LCContainers for a second case.
        let report = try installer.uninstall(bundleId: "studio.blackpaw.guest.pdeadbeef")
        #expect(!exists(doomed.appURL))
        #expect(exists(dataDir(doomed.dataUUID).appendingPathComponent("state")))
        #expect(report.removedDataUUIDs.isEmpty)
        #expect(report.skippedContainers == [doomed.dataUUID])
    }

    @Test func containerReferencedByAnotherAppsLCContainersIsKept() throws {
        let doomed = try install("studio.blackpaw.guest.pdeadbeef")
        let other = try install("studio.blackpaw.guest.pcafef00d")
        try rewriteAppInfo(of: other, ["LCDataUUID": other.dataUUID,
                                       "LCContainers": [["folderName": doomed.dataUUID.lowercased()]]])
        _ = try installer.uninstall(bundleId: "studio.blackpaw.guest.pdeadbeef")
        #expect(exists(dataDir(doomed.dataUUID).appendingPathComponent("state")))
    }

    // MARK: (d) order and (e) untouchables

    @Test func tweaksAndDataRootSurviveAndNothingOutsideRootChanges() throws {
        try install("studio.blackpaw.guest.pa1b2c3d4")
        let tweaks = docs.appendingPathComponent("Tweaks")
        try Data("t".utf8).write(to: tweaks.appendingPathComponent("keep"))
        let neighbour = sandbox.appendingPathComponent("neighbour")
        try fill(neighbour)
        _ = try installer.uninstall(bundleId: "studio.blackpaw.guest.pa1b2c3d4")
        #expect(exists(tweaks.appendingPathComponent("keep")))
        #expect(exists(docs.appendingPathComponent("Data/Application")))
        #expect(exists(docs.appendingPathComponent("Applications")))
        #expect(exists(neighbour.appendingPathComponent("state")))
    }

    @Test func appIsRemovedBeforeDataSoAFailedDataRemovalLeavesOnlyAnOrphanContainer() throws {
        let guest = try install("studio.blackpaw.guest.pa1b2c3d4")
        // A read-only parent makes removing the container fail after the app is already gone.
        let dataRoot = docs.appendingPathComponent("Data/Application")
        try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dataRoot.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dataRoot.path) }
        #expect(throws: (any Error).self) { try installer.uninstall(bundleId: "studio.blackpaw.guest.pa1b2c3d4") }
        #expect(!exists(guest.appURL))
        #expect(exists(dataDir(guest.dataUUID)))
    }
}
