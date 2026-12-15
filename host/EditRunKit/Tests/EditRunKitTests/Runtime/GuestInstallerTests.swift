import Testing
import Foundation
@testable import EditRunKit

@Suite struct GuestInstallerTests {
    let fm = FileManager.default
    let sandbox: URL
    let docs: URL

    init() throws {
        sandbox = fm.temporaryDirectory.appendingPathComponent("GuestInstallerTests-\(UUID().uuidString)")
        docs = sandbox.appendingPathComponent("Documents")
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
    }

    /// A built guest bundle as GuestPackager leaves it: an executable plus Info.plist.
    func builtApp(_ marker: String) throws -> URL {
        let app = sandbox.appendingPathComponent("build-\(UUID().uuidString)/Hello.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try Data(marker.utf8).write(to: app.appendingPathComponent("Hello"))
        let info: [String: Any] = ["CFBundleExecutable": "Hello", "CFBundleIdentifier": "studio.blackpaw.guest.hello"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        return app
    }

    func appInfo(_ guest: InstalledGuest) throws -> [String: Any] {
        let data = try Data(contentsOf: guest.appURL.appendingPathComponent("LCAppInfo.plist"))
        return try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func freshInstallWritesLiveContainerLayout() throws {
        let guest = try GuestInstaller(root: docs).install(app: try builtApp("v1"), bundleId: "studio.blackpaw.guest.hello")

        #expect(guest.appURL == docs.appendingPathComponent("Applications/studio.blackpaw.guest.hello.app"))
        #expect(guest.folderName == "studio.blackpaw.guest.hello.app")
        #expect(fm.fileExists(atPath: guest.appURL.appendingPathComponent("Hello").path))
        #expect(fm.fileExists(atPath: guest.appURL.appendingPathComponent("Info.plist").path))

        var isDir: ObjCBool = false
        #expect(fm.fileExists(atPath: docs.appendingPathComponent("Data/Application/\(guest.dataUUID)").path, isDirectory: &isDir) && isDir.boolValue)
        // AppSceneViewController bookmarks Documents/Tweaks; a missing folder would crash the launch.
        #expect(fm.fileExists(atPath: docs.appendingPathComponent("Tweaks").path, isDirectory: &isDir) && isDir.boolValue)

        let info = try appInfo(guest)
        #expect(info["LCDataUUID"] as? String == guest.dataUUID)
        #expect(info["dontInjectTweakLoader"] as? Bool == true)
        #expect(info["dontLoadTweakLoader"] as? Bool == true)
        #expect(info["lcDisableSecItemHooks"] as? Bool == true)
        let containers = try #require(info["LCContainers"] as? [[String: String]])
        #expect(containers == [["folderName": guest.dataUUID, "name": guest.dataUUID]])
        #expect(UUID(uuidString: guest.dataUUID) != nil)
    }

    @Test func reinstallKeepsDataContainerAndReplacesBinary() throws {
        let installer = GuestInstaller(root: docs)
        let first = try installer.install(app: try builtApp("v1"), bundleId: "studio.blackpaw.guest.hello")
        let dataDir = docs.appendingPathComponent("Data/Application/\(first.dataUUID)")
        let saved = dataDir.appendingPathComponent("Library/Preferences/state.plist")
        try fm.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("tap count".utf8).write(to: saved)
        try Data("stale".utf8).write(to: first.appURL.appendingPathComponent("OldResource"))

        let second = try installer.install(app: try builtApp("v2"), bundleId: "studio.blackpaw.guest.hello")

        #expect(second.dataUUID == first.dataUUID)
        #expect(try Data(contentsOf: saved) == Data("tap count".utf8))
        #expect(try Data(contentsOf: second.appURL.appendingPathComponent("Hello")) == Data("v2".utf8))
        #expect(!fm.fileExists(atPath: second.appURL.appendingPathComponent("OldResource").path))
        #expect(try appInfo(second)["LCPatchRevision"] == nil)  // fresh binary must be re-patched and re-signed
    }

    @Test(arguments: ["../evil", "a/b", "..", ".hidden", "", "studio..x/.."])
    func rejectsUnsafeBundleIds(_ bundleId: String) throws {
        let app = try builtApp("v1")
        #expect(throws: GuestInstallerError.invalidBundleId) {
            try GuestInstaller(root: docs).install(app: app, bundleId: bundleId)
        }
        let installed = (try? fm.contentsOfDirectory(atPath: docs.appendingPathComponent("Applications").path)) ?? []
        #expect(installed.isEmpty)
    }

    @Test func missingSourceAppThrows() throws {
        let missing = sandbox.appendingPathComponent("nope/Hello.app")
        #expect(throws: GuestInstallerError.missingApp) {
            try GuestInstaller(root: docs).install(app: missing, bundleId: "studio.blackpaw.guest.hello")
        }
    }

    // MARK: installed(bundleId:)

    func builtApp(_ marker: String, build: Int, executable: String = "Hello") throws -> URL {
        let app = try builtApp(marker)
        let info: [String: Any] = ["CFBundleExecutable": executable, "CFBundleVersion": String(build)]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        return app
    }

    @Test func installedRebuildsTheGuestFromDisk() throws {
        let installer = GuestInstaller(root: docs)
        let guest = try installer.install(app: try builtApp("v1", build: 7), bundleId: "studio.blackpaw.guest.hello")
        let app = try installer.installed(bundleId: "studio.blackpaw.guest.hello")
        #expect(app.guest == guest)
        #expect(app.guest.dataUUID == guest.dataUUID)
        #expect(app.buildNumber == 7)
        #expect(app.executable == "Hello")
        let mtime = try fm.attributesOfItem(atPath: guest.appURL.appendingPathComponent("LCAppInfo.plist").path)[.modificationDate] as? Date
        #expect(app.installedAt == mtime)
    }

    @Test func installedWithoutBuildNumberIsNil() throws {
        let installer = GuestInstaller(root: docs)
        _ = try installer.install(app: try builtApp("v1"), bundleId: "studio.blackpaw.guest.hello")
        #expect(try installer.installed(bundleId: "studio.blackpaw.guest.hello").buildNumber == nil)
    }

    @Test func installedThrowsWhenMissing() throws {
        #expect(throws: GuestInstallerError.notInstalled) {
            try GuestInstaller(root: docs).installed(bundleId: "studio.blackpaw.guest.nope")
        }
    }

    @Test func installedThrowsWithoutLCAppInfo() throws {
        let installer = GuestInstaller(root: docs)
        let guest = try installer.install(app: try builtApp("v1"), bundleId: "studio.blackpaw.guest.hello")
        try fm.removeItem(at: guest.appURL.appendingPathComponent("LCAppInfo.plist"))
        #expect(throws: GuestInstallerError.notInstalled) {
            try installer.installed(bundleId: "studio.blackpaw.guest.hello")
        }
    }

    @Test func installedRefusesAFifoInfoPlistInsteadOfHanging() throws {
        let installer = GuestInstaller(root: docs)
        let guest = try installer.install(app: try builtApp("v1", build: 7), bundleId: "studio.blackpaw.guest.hello")
        let plist = guest.appURL.appendingPathComponent("Info.plist")
        try fm.removeItem(at: plist)
        #expect(mkfifo(plist.path, 0o644) == 0)
        #expect(throws: GuestInstallerError.notInstalled) {
            try installer.installed(bundleId: "studio.blackpaw.guest.hello")
        }
    }

    @Test func installedRefusesAnOversizedInfoPlist() throws {
        let installer = GuestInstaller(root: docs)
        let guest = try installer.install(app: try builtApp("v1", build: 7), bundleId: "studio.blackpaw.guest.hello")
        var info: [String: Any] = ["CFBundleExecutable": "Hello", "CFBundleVersion": "7"]
        info["Padding"] = String(repeating: "x", count: GuestInstaller.maxPlistBytes + 1)
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: guest.appURL.appendingPathComponent("Info.plist"))
        #expect(throws: GuestInstallerError.notInstalled) {
            try installer.installed(bundleId: "studio.blackpaw.guest.hello")
        }
    }

    @Test func installedRefusesASymlinkedInfoPlist() throws {
        let installer = GuestInstaller(root: docs)
        let guest = try installer.install(app: try builtApp("v1", build: 7), bundleId: "studio.blackpaw.guest.hello")
        let plist = guest.appURL.appendingPathComponent("Info.plist")
        let elsewhere = sandbox.appendingPathComponent("elsewhere.plist")
        try fm.moveItem(at: plist, to: elsewhere)
        try fm.createSymbolicLink(at: plist, withDestinationURL: elsewhere)
        #expect(throws: GuestInstallerError.notInstalled) {
            try installer.installed(bundleId: "studio.blackpaw.guest.hello")
        }
    }

    @Test func installedThrowsOnInvalidBundleId() throws {
        #expect(throws: GuestInstallerError.invalidBundleId) {
            try GuestInstaller(root: docs).installed(bundleId: "../evil")
        }
    }

    @Test func installedThrowsWhenDataUUIDIsNotAUUID() throws {
        let installer = GuestInstaller(root: docs)
        let guest = try installer.install(app: try builtApp("v1"), bundleId: "studio.blackpaw.guest.hello")
        let bad = try PropertyListSerialization.data(fromPropertyList: ["LCDataUUID": "../x"], format: .binary, options: 0)
        try bad.write(to: guest.appURL.appendingPathComponent("LCAppInfo.plist"))
        #expect(throws: GuestInstallerError.notInstalled) {
            try installer.installed(bundleId: "studio.blackpaw.guest.hello")
        }
    }

    @Test func installedBundleIDsSkipsStagingAndSymlinks() throws {
        let installer = GuestInstaller(root: docs)
        _ = try installer.install(app: try builtApp("a"), bundleId: "studio.blackpaw.guest.b")
        _ = try installer.install(app: try builtApp("b"), bundleId: "studio.blackpaw.guest.a")
        let apps = docs.appendingPathComponent("Applications")
        try fm.createDirectory(at: apps.appendingPathComponent(".studio.blackpaw.guest.c.app.staging"), withIntermediateDirectories: true)
        try fm.createDirectory(at: apps.appendingPathComponent(".hidden.app"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: apps.appendingPathComponent("studio.blackpaw.guest.link.app"),
                                  withDestinationURL: sandbox)
        try Data().write(to: apps.appendingPathComponent("studio.blackpaw.guest.file.app"))
        try fm.createDirectory(at: apps.appendingPathComponent("not-a-bundle"), withIntermediateDirectories: true)
        #expect(installer.installedBundleIDs() == ["studio.blackpaw.guest.a", "studio.blackpaw.guest.b"])
    }

    @Test func installedBundleIDsIsEmptyWithoutApplicationsFolder() {
        #expect(GuestInstaller(root: docs).installedBundleIDs().isEmpty)
    }
}
