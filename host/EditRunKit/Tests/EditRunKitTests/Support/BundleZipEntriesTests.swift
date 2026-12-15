import Testing
import Foundation
@testable import EditRunKit

@Suite struct BundleZipEntriesTests {
    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("BundleZipTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeApp(in dir: URL, named name: String = "X.app") throws -> URL {
        let app = dir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let exe = app.appendingPathComponent("X")
        try Data("exe".utf8).write(to: exe)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        try Data("plist".utf8).write(to: app.appendingPathComponent("Info.plist"))
        return app
    }

    @Test func layoutIsPayloadSlashAppWithModesKept() throws {
        let app = try makeApp(in: try scratch())
        let entries = try BundleZipEntries.entries(of: app, under: "Payload/X.app")
        #expect(entries.map(\.path) == ["Payload/X.app/", "Payload/X.app/Info.plist", "Payload/X.app/X"])
        let exe = try #require(entries.first { $0.path == "Payload/X.app/X" })
        #expect(exe.mode == 0o100755)
        let plist = try #require(entries.first { $0.path == "Payload/X.app/Info.plist" })
        #expect(plist.mode == 0o100644)
        #expect(entries.first?.isDirectory == true)
    }

    @Test func nestedFoldersComeBeforeTheirContentsInASortedOrder() throws {
        let app = try makeApp(in: try scratch())
        let nested = app.appendingPathComponent("Frameworks/Lib.framework", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("b".utf8).write(to: nested.appendingPathComponent("Lib"))
        let paths = try BundleZipEntries.entries(of: app, under: "Payload/X.app").map(\.path)
        #expect(paths == [
            "Payload/X.app/", "Payload/X.app/Frameworks/", "Payload/X.app/Frameworks/Lib.framework/",
            "Payload/X.app/Frameworks/Lib.framework/Lib", "Payload/X.app/Info.plist", "Payload/X.app/X",
        ])
    }

    @Test func anEmptySubfolderIsKept() throws {
        let app = try makeApp(in: try scratch())
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Empty"), withIntermediateDirectories: true)
        let paths = try BundleZipEntries.entries(of: app, under: "Payload/X.app").map(\.path)
        #expect(paths.contains("Payload/X.app/Empty/"))
    }

    @Test func aSymlinkInsideTheTreeIsRejected() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        try FileManager.default.createSymbolicLink(at: app.appendingPathComponent("link"),
                                                   withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        #expect(throws: BundleZipError.symlink("link")) {
            try BundleZipEntries.entries(of: app, under: "Payload/X.app")
        }
    }

    @Test func aSymlinkedFolderInsideTheTreeIsRejectedNotFollowed() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        try FileManager.default.createSymbolicLink(at: app.appendingPathComponent("Dir"),
                                                   withDestinationURL: dir)
        #expect(throws: BundleZipError.symlink("Dir")) {
            try BundleZipEntries.entries(of: app, under: "Payload/X.app")
        }
    }

    @Test func aSymlinkedRootIsRejected() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        let link = dir.appendingPathComponent("Link.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)
        #expect(throws: BundleZipError.symlink("Link.app")) {
            try BundleZipEntries.entries(of: link, under: "Payload/X.app")
        }
    }

    @Test func aMissingRootThrowsNotFound() throws {
        let dir = try scratch()
        #expect(throws: BundleZipError.notFound) {
            try BundleZipEntries.entries(of: dir.appendingPathComponent("Nope.app"), under: "Payload/Nope.app")
        }
    }

    @Test func aHardLinkIsRejected() throws {
        let dir = try scratch()
        let app = try makeApp(in: dir)
        let outside = dir.appendingPathComponent("outside-secret")
        try Data("secret".utf8).write(to: outside)
        try FileManager.default.linkItem(at: outside, to: app.appendingPathComponent("stolen"))
        #expect(throws: BundleZipError.hardLink("stolen")) {
            try BundleZipEntries.entries(of: app, under: "Payload/X.app")
        }
    }

    @Test func aFifoIsRejectedWithoutBlocking() throws {
        let app = try makeApp(in: try scratch())
        #expect(mkfifo(app.appendingPathComponent("pipe").path, 0o644) == 0)
        #expect(throws: BundleZipError.unsupported("pipe")) {
            try BundleZipEntries.entries(of: app, under: "Payload/X.app")
        }
    }

    @Test func aFileOverThePerFileLimitIsRejectedBeforeAnythingIsRead() throws {
        let app = try makeApp(in: try scratch())
        try Data(repeating: 1, count: 51).write(to: app.appendingPathComponent("big"))
        #expect(throws: BundleZipError.tooLarge("big")) {
            try BundleZipEntries.entries(of: app, under: "Payload/X.app", limits: ZipLimits(maxFileBytes: 50, maxTotalBytes: 10_000))
        }
    }

    @Test func aBundleOverTheTotalLimitIsRejected() throws {
        let app = try makeApp(in: try scratch())   // exe 3 B + plist 5 B
        for name in ["a", "b", "c"] { try Data(repeating: 1, count: 40).write(to: app.appendingPathComponent(name)) }
        #expect(throws: BundleZipError.tooLarge("<total>")) {
            try BundleZipEntries.entries(of: app, under: "Payload/X.app", limits: ZipLimits(maxFileBytes: 50, maxTotalBytes: 100))
        }
    }

    @Test func aBundleAtTheLimitsPasses() throws {
        let app = try makeApp(in: try scratch())
        try Data(repeating: 1, count: 50).write(to: app.appendingPathComponent("edge"))
        #expect(throws: Never.self) {
            try BundleZipEntries.entries(of: app, under: "Payload/X.app", limits: ZipLimits(maxFileBytes: 50, maxTotalBytes: 100))
        }
    }
}
