import Testing
import Foundation
import CryptoKit
@testable import EditRunKit

@Suite(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/unzip"))) struct GuestInstallerPristineTests {
    let fm = FileManager.default
    let sandbox: URL
    let docs: URL
    let bundleId = "studio.blackpaw.guest.hello"

    init() throws {
        sandbox = fm.temporaryDirectory.appendingPathComponent("GuestInstallerPristineTests-\(UUID().uuidString)")
        docs = sandbox.appendingPathComponent("Documents")
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
    }

    /// A 64-bit Mach-O header with the given file type (2 = executable, 6 = dylib) plus filler.
    func machO(fileType: UInt32) -> Data {
        var data = Data()
        for word in [UInt32(0xfeedfacf), 0x0100000c, 0, fileType, 0, 0, 0, 0] {
            withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
        }
        return data + Data(repeating: 0xAB, count: 2_000)
    }

    /// A built guest as the linker and packager leave it: an `MH_EXECUTE`, a plist, an asset.
    func builtApp() throws -> URL {
        let app = sandbox.appendingPathComponent("build-\(UUID().uuidString)/Hello.app")
        try fm.createDirectory(at: app.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        let exe = app.appendingPathComponent("Hello")
        try machO(fileType: 2).write(to: exe)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        try Data("asset".utf8).write(to: app.appendingPathComponent("Assets/a.txt"))
        let info: [String: Any] = ["CFBundleExecutable": "Hello", "CFBundleIdentifier": bundleId, "CFBundleVersion": "7"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        return app
    }

    func treeHash(_ root: URL) throws -> String {
        var hasher = SHA256()
        for path in (fm.subpaths(atPath: root.path) ?? []).sorted() {
            hasher.update(data: Data(path.utf8))
            let url = root.appendingPathComponent(path)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue {
                hasher.update(data: try Data(contentsOf: url))
                hasher.update(data: Data(String((try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0).utf8))
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// What LiveContainer's `patchExecAndSignIfNeed` does to the installed bundle: the binary becomes `MH_DYLIB`,
    /// and signing adds files.
    func simulateLiveContainerPatch(on guest: InstalledGuest) throws {
        let exe = guest.appURL.appendingPathComponent("Hello")
        try machO(fileType: 6).write(to: exe)
        try fm.createDirectory(at: guest.appURL.appendingPathComponent("_CodeSignature"), withIntermediateDirectories: true)
        try Data("signed".utf8).write(to: guest.appURL.appendingPathComponent("_CodeSignature/CodeResources"))
    }

    /// The bytes of `Payload/*.app/Hello` inside the archive.
    func exportedExecutable(_ ipa: URL) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", ipa.path, "Payload/Hello.app/Hello"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
    }

    func fileType(of exe: Data) -> UInt32 {
        exe.subdata(in: 12..<16).withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
    }

    @Test func snapshotIsByteIdenticalToTheBuild() throws {
        let app = try builtApp()
        try GuestInstaller(root: docs).install(app: app, bundleId: bundleId)

        let pristine = try GuestInstaller(root: docs).pristine(bundleId: bundleId)
        #expect(try treeHash(pristine.appURL) == treeHash(app))
        #expect(pristine.executable == "Hello")
        #expect(pristine.buildNumber == 7)
    }

    @Test func snapshotIsACloneNotALink() throws {
        try GuestInstaller(root: docs).install(app: try builtApp(), bundleId: bundleId)
        let pristine = try GuestInstaller(root: docs).pristine(bundleId: bundleId)
        // A hard link would let a write through the installed copy reach the snapshot; the exporter refuses them too.
        for path in ["Hello", "Info.plist", "Assets/a.txt"] {
            let attributes = try fm.attributesOfItem(atPath: pristine.appURL.appendingPathComponent(path).path)
            #expect(attributes[.referenceCount] as? Int == 1, "\(path)")
        }
    }

    /// The device bug: LiveContainer rewrites the installed binary to a dylib, and the export read that copy.
    @Test func exportSurvivesLiveContainerPatchingTheInstalledCopy() throws {
        let installer = GuestInstaller(root: docs)
        let app = try builtApp()
        let guest = try installer.install(app: app, bundleId: bundleId)
        try simulateLiveContainerPatch(on: guest)

        #expect(try treeHash(installer.pristine(bundleId: bundleId).appURL) == treeHash(app))

        let exporter = IPAExporter(exportsDir: sandbox.appendingPathComponent("Exports"),
                                   icons: { Data("png\($0)".utf8) }, usage: [:])
        // The patched install itself can no longer be exported...
        #expect(throws: ExportError.notStandalone) {
            try exporter.export(app: guest.appURL, appName: "Hello", bundleVersion: "7.1")
        }
        // ...but the snapshot can, and it still holds an executable.
        let ipa = try exporter.export(app: try installer.pristine(bundleId: bundleId).appURL, appName: "Hello", bundleVersion: "7.1")
        #expect(fileType(of: try exportedExecutable(ipa)) == 2)
    }

    @Test func reinstallReplacesTheSnapshot() throws {
        let installer = GuestInstaller(root: docs)
        try installer.install(app: try builtApp(), bundleId: bundleId)
        let second = try builtApp()
        try Data("asset2".utf8).write(to: second.appendingPathComponent("Assets/a.txt"))
        try installer.install(app: second, bundleId: bundleId)

        #expect(try treeHash(installer.pristine(bundleId: bundleId).appURL) == treeHash(second))
        #expect(try fm.contentsOfDirectory(atPath: docs.appendingPathComponent("Pristine").path) == ["\(bundleId).app"])
    }

    @Test func missingSnapshotIsReportedNotFabricated() throws {
        let installer = GuestInstaller(root: docs)
        #expect(throws: GuestInstallerError.noSnapshot) { try installer.pristine(bundleId: bundleId) }
        // Installed before snapshots existed: an install with no Pristine folder.
        try installer.install(app: try builtApp(), bundleId: bundleId)
        try fm.removeItem(at: docs.appendingPathComponent("Pristine"))
        #expect(throws: GuestInstallerError.noSnapshot) { try installer.pristine(bundleId: bundleId) }
        #expect(ExportError.needsRebuild.userMessage == "Build this app again to export it.")
    }

    @Test func aSymlinkedSnapshotIsNotRead() throws {
        let installer = GuestInstaller(root: docs)
        let elsewhere = try builtApp()
        try fm.createDirectory(at: docs.appendingPathComponent("Pristine"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: docs.appendingPathComponent("Pristine/\(bundleId).app"), withDestinationURL: elsewhere)
        #expect(throws: GuestInstallerError.noSnapshot) { try installer.pristine(bundleId: bundleId) }
    }

    @Test func uninstallRemovesTheSnapshot() throws {
        let installer = GuestInstaller(root: docs)
        try installer.install(app: try builtApp(), bundleId: bundleId)
        let sibling = "studio.blackpaw.guest.other"
        try installer.install(app: try builtApp(), bundleId: sibling)

        try installer.uninstall(bundleId: bundleId)

        #expect(throws: GuestInstallerError.noSnapshot) { try installer.pristine(bundleId: bundleId) }
        #expect(try installer.pristine(bundleId: sibling).executable == "Hello")
    }

    @Test func uninstallRemovesALeftoverSnapshotEvenWithNoInstall() throws {
        let installer = GuestInstaller(root: docs)
        try installer.install(app: try builtApp(), bundleId: bundleId)
        try fm.removeItem(at: docs.appendingPathComponent("Applications/\(bundleId).app"))

        try installer.uninstall(bundleId: bundleId)

        #expect(throws: GuestInstallerError.noSnapshot) { try installer.pristine(bundleId: bundleId) }
    }

    @Test func sweepRemovesAbandonedTempFoldersButKeepsSnapshots() throws {
        let installer = GuestInstaller(root: docs)
        try installer.install(app: try builtApp(), bundleId: bundleId)
        let pristine = docs.appendingPathComponent("Pristine")
        let abandoned = pristine.appendingPathComponent(".\(bundleId).app.\(UUID().uuidString).tmp")
        try fm.createDirectory(at: abandoned.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: abandoned.appendingPathComponent("Assets/a.txt"))
        let unrelated = pristine.appendingPathComponent("notes.tmp")
        try Data("keep".utf8).write(to: unrelated)

        installer.sweepAbandonedSnapshots()

        #expect(!fm.fileExists(atPath: abandoned.path))
        #expect(fm.fileExists(atPath: unrelated.path))
        #expect(try installer.pristine(bundleId: bundleId).executable == "Hello")
    }

    @Test func sweepRemovesATempSymlinkWithoutFollowingIt() throws {
        let installer = GuestInstaller(root: docs)
        let target = sandbox.appendingPathComponent("outside")
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try Data("precious".utf8).write(to: target.appendingPathComponent("f.txt"))
        let pristine = docs.appendingPathComponent("Pristine")
        try fm.createDirectory(at: pristine, withIntermediateDirectories: true)
        let link = pristine.appendingPathComponent(".\(bundleId).app.\(UUID().uuidString).tmp")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)

        installer.sweepAbandonedSnapshots()

        #expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) == nil)
        #expect(fm.fileExists(atPath: target.appendingPathComponent("f.txt").path))
    }

    @Test func sweepWithNoPristineFolderIsANoOp() {
        GuestInstaller(root: docs).sweepAbandonedSnapshots()
    }
}
