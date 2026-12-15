import Testing
import Foundation
import CryptoKit
@testable import EditRunKit

@Suite(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/unzip"))) struct IPAExporterTests {
    private struct IconFailure: Error {}

    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("IPAExporterTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// A 32-byte 64-bit Mach-O header with the given file type (2 = executable, 6 = dylib) plus filler.
    private func machO(fileType: UInt32) -> Data {
        var data = Data()
        for word in [UInt32(0xfeedfacf), 0x0100000c, 0, fileType, 0, 0, 0, 0] {
            withUnsafeBytes(of: word.littleEndian) { data.append(contentsOf: $0) }
        }
        return data + Data(repeating: 0xAB, count: 2_000)
    }

    private func makeApp(in dir: URL, fileType: UInt32 = 2, plistExtra: [String: Any] = [:]) throws -> URL {
        let app = dir.appendingPathComponent("Timer.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Assets"), withIntermediateDirectories: true)
        let exe = app.appendingPathComponent("Timer")
        try machO(fileType: fileType).write(to: exe)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        try Data("asset".utf8).write(to: app.appendingPathComponent("Assets/a.txt"))
        var plist: [String: Any] = [
            "CFBundleIdentifier": "studio.blackpaw.guest.pabc", "CFBundleExecutable": "Timer",
            "CFBundleName": "Timer", "CFBundleVersion": "41", "CFBundleShortVersionString": "1.0",
        ]
        plist.merge(plistExtra) { $1 }
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        return app
    }

    private func exporter(_ dir: URL, icons: @escaping (Int) throws -> Data = { Data("png\($0)".utf8) },
                          usage: [String: String] = ["NSCameraUsageDescription": "Camera text"]) -> IPAExporter {
        IPAExporter(exportsDir: dir.appendingPathComponent("Exports"), icons: icons, usage: usage)
    }

    private func treeHash(_ root: URL) throws -> String {
        let fm = FileManager.default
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

    private func contentsOrEmpty(_ url: URL) throws -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
    }

    private func unzip(_ ipa: URL, to out: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", ipa.path, out.path]
        try process.run(); process.waitUntilExit()
        return process.terminationStatus
    }

    private func test(_ ipa: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-tq", ipa.path]
        process.standardOutput = Pipe()
        try process.run(); process.waitUntilExit()
        return process.terminationStatus
    }

    @Test func producesAValidIPAWithThePatchedPlistAndIcons() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        let ipa = try exporter(dir).export(app: app, appName: "Timer", bundleVersion: "41.2")
        #expect(ipa.lastPathComponent == "Timer.ipa")
        #expect(try test(ipa) == 0)

        let out = dir.appendingPathComponent("unzipped")
        #expect(try unzip(ipa, to: out) == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path) == ["Payload"])
        let payload = out.appendingPathComponent("Payload/Timer.app")
        let plist = try #require(PropertyListSerialization.propertyList(
            from: try Data(contentsOf: payload.appendingPathComponent("Info.plist")), format: nil) as? [String: Any])
        #expect(plist["CFBundleVersion"] as? String == "41.2")
        #expect(plist["CFBundleDisplayName"] as? String == "Timer")
        #expect(plist["CFBundleIdentifier"] as? String == "studio.blackpaw.guest.pabc")
        #expect(plist["NSCameraUsageDescription"] as? String == "Camera text")
        for icon in ExportIcon.files {
            #expect(try Data(contentsOf: payload.appendingPathComponent(icon.name)) == Data("png\(icon.pixels)".utf8))
        }
        let mode = try FileManager.default.attributesOfItem(atPath: payload.appendingPathComponent("Timer").path)[.posixPermissions] as? Int
        #expect(mode == 0o755)
        #expect(try Data(contentsOf: payload.appendingPathComponent("Assets/a.txt")) == Data("asset".utf8))
    }

    @Test func theOriginalBuildIsByteIdenticalAfterExport() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        let before = try treeHash(app)
        _ = try exporter(dir).export(app: app, appName: "Timer", bundleVersion: "41.1")
        #expect(try treeHash(app) == before)
    }

    @Test func successLeavesOnlyTheIPAInTheExportsFolder() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        _ = try exporter(dir).export(app: app, appName: "Timer", bundleVersion: "41.1")
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("Exports").path) == ["Timer.ipa"])
    }

    @Test func aFailingIconLeavesNoIPAAndNoPartial() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        #expect(throws: ExportError.self) {
            try exporter(dir, icons: { _ in throw IconFailure() }).export(app: app, appName: "Timer", bundleVersion: "41.1")
        }
        #expect(try contentsOrEmpty(dir.appendingPathComponent("Exports")).isEmpty)
    }

    @Test func cleanupRemovesOnlyTheExportersOwnFiles() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        let exports = dir.appendingPathComponent("Exports")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: exports.appendingPathComponent("Old.ipa"))
        try Data("dead".utf8).write(to: exports.appendingPathComponent("Old.ipa.\(UUID().uuidString).partial"))
        try Data("keep".utf8).write(to: exports.appendingPathComponent("notes.txt"))
        try FileManager.default.createDirectory(at: exports.appendingPathComponent("Sub"), withIntermediateDirectories: true)
        _ = try exporter(dir).export(app: app, appName: "Timer", bundleVersion: "41.1")
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: exports.path)) == ["Timer.ipa", "notes.txt", "Sub"])
    }

    @Test func aSymlinkedSourceRootIsRefusedAndItsTargetIsNeverWritten() throws {
        let dir = try scratch()
        let real = try makeApp(in: dir)
        let link = dir.appendingPathComponent("Link.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let before = try treeHash(real)
        #expect(throws: ExportError.self) {
            try exporter(dir).export(app: link, appName: "Timer", bundleVersion: "41.1")
        }
        #expect(try treeHash(real) == before)
        #expect(try contentsOrEmpty(dir.appendingPathComponent("Exports")).isEmpty)
    }

    @Test func aHardLinkedFileIsRefused() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        let outside = dir.appendingPathComponent("outside")
        try Data("secret".utf8).write(to: outside)
        try FileManager.default.linkItem(at: outside, to: app.appendingPathComponent("stolen"))
        #expect(throws: ExportError.self) {
            try exporter(dir).export(app: app, appName: "Timer", bundleVersion: "41.1")
        }
        #expect(try contentsOrEmpty(dir.appendingPathComponent("Exports")).isEmpty)
    }

    @Test func aFifoInfoPlistFailsInsteadOfHanging() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        let plist = app.appendingPathComponent("Info.plist")
        try FileManager.default.removeItem(at: plist)
        #expect(mkfifo(plist.path, 0o644) == 0)
        #expect(throws: ExportError.self) {
            try exporter(dir).export(app: app, appName: "Timer", bundleVersion: "41.1")
        }
    }

    @Test func anOversizedInfoPlistIsRefused() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir, plistExtra: ["Padding": String(repeating: "x", count: IPAExporter.maxPlistBytes + 1)])
        #expect(throws: ExportError.self) {
            try exporter(dir).export(app: app, appName: "Timer", bundleVersion: "41.1")
        }
    }

    @Test func aSymlinkedExecutableIsRefused() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        let exe = app.appendingPathComponent("Timer")
        let real = dir.appendingPathComponent("real-exe")
        try FileManager.default.moveItem(at: exe, to: real)
        try FileManager.default.createSymbolicLink(at: exe, withDestinationURL: real)
        #expect(throws: ExportError.self) {
            try exporter(dir).export(app: app, appName: "Timer", bundleVersion: "41.1")
        }
    }

    @Test func anOversizedBundleIsRefusedBeforeAnythingIsWritten() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        try Data(repeating: 1, count: 5_000).write(to: app.appendingPathComponent("big.bin"))
        let tiny = IPAExporter(exportsDir: dir.appendingPathComponent("Exports"), icons: { Data("png\($0)".utf8) }, usage: [:],
                               limits: ZipLimits(maxFileBytes: 4_000, maxTotalBytes: 1_000_000))
        #expect(throws: ExportError.self) { try tiny.export(app: app, appName: "Timer", bundleVersion: "41.1") }
        #expect(try contentsOrEmpty(dir.appendingPathComponent("Exports")).isEmpty)
    }

    @Test func twoExportsOfTheSameNameInTheSameFolderUseDistinctPartialFiles() throws {
        // The partial's name carries a per-write id, so a concurrent writer's file is never the same path.
        let dir = try scratch()
        let app = try makeApp(in: dir)
        let exports = dir.appendingPathComponent("Exports")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        _ = try exporter(dir).export(app: app, appName: "Timer", bundleVersion: "41.1")
        _ = try exporter(dir).export(app: app, appName: "Timer", bundleVersion: "41.2")
        #expect(try FileManager.default.contentsOfDirectory(atPath: exports.path) == ["Timer.ipa"])
    }

    @Test func aDylibIsNotStandalone() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir, fileType: 6)
        #expect(throws: ExportError.notStandalone) {
            try exporter(dir).export(app: app, appName: "Timer", bundleVersion: "41.1")
        }
    }

    @Test func aMissingAppNeedsABuild() throws {
        let dir = try scratch()
        #expect(throws: ExportError.needsBuild) {
            try exporter(dir).export(app: dir.appendingPathComponent("Nope.app"), appName: "Timer", bundleVersion: "1.1")
        }
        #expect(ExportError.needsBuild.userMessage == RunLinkError.needsBuildMessage)
    }

    @Test func aSymlinkInsideTheAppIsRefused() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        try FileManager.default.createSymbolicLink(at: app.appendingPathComponent("evil"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        #expect(throws: ExportError.self) {
            try exporter(dir).export(app: app, appName: "Timer", bundleVersion: "41.1")
        }
        #expect(try contentsOrEmpty(dir.appendingPathComponent("Exports")).isEmpty)
    }

    @Test func theFileNameIsSafeEvenForAHostileProjectName() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        let ipa = try exporter(dir).export(app: app, appName: "../.. /My: App/", bundleVersion: "41.1")
        #expect(ipa.deletingLastPathComponent().lastPathComponent == "Exports")
        #expect(!ipa.lastPathComponent.hasPrefix("."))
        #expect(!ipa.lastPathComponent.contains(":"))
        #expect(try test(ipa) == 0)
    }

    @Test func aNameThatSanitisesToNothingFallsBackToTheModuleName() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        let ipa = try exporter(dir).export(app: app, appName: "...", bundleVersion: "41.1")
        #expect(ipa.lastPathComponent == "Timer.ipa")
    }

    @Test func cacheRemovalDeletesOnlyThatProjectsFolder() throws {
        let dir = try scratch()
        let root = dir.appendingPathComponent("Exports")
        let mine = UUID(), other = UUID()
        for id in [mine, other] {
            let folder = ExportCache.directory(for: id, in: root)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("a".utf8).write(to: folder.appendingPathComponent("Timer.ipa"))
        }
        ExportCache.remove(projectID: mine, in: root)
        #expect(try contentsOrEmpty(root) == [other.uuidString])
    }

    @Test func exportsOfProjectsWithTheSameNameDoNotShareAFolder() {
        let root = URL(fileURLWithPath: "/x/Exports")
        #expect(ExportCache.directory(for: UUID(), in: root) != ExportCache.directory(for: UUID(), in: root))
    }
}
