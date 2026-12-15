import Foundation
import Testing
@testable import EditRunKit

@Suite struct RunsScreenshotStoreTests {
    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ShotStore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("ts-agent-Foo/app-run-1"), withIntermediateDirectories: true)
        return root
    }
    private func ref(_ file: String) -> ScreenshotRef {
        ScreenshotRef(run: "app-run-1", file: file, bytes: 4, width: 1, height: 1, screen: nil)
    }

    @Test func readsAFileUnderTheRunsRoot() throws {
        let root = try makeRoot()
        try Data("JPEG".utf8).write(to: root.appendingPathComponent("ts-agent-Foo/app-run-1/shot.jpg"))
        #expect(RunsScreenshotStore(root: root).read(ref("ts-agent-Foo/app-run-1/shot.jpg")) == Data("JPEG".utf8))
    }

    @Test func readsAStepsPicture() throws {
        let root = try makeRoot()
        try Data("JPEG".utf8).write(to: root.appendingPathComponent("ts-agent-Foo/app-run-1/step-12.jpg"))
        #expect(RunsScreenshotStore(root: root).read(ref("ts-agent-Foo/app-run-1/step-12.jpg")) == Data("JPEG".utf8))
    }

    @Test func aMissingFileIsNil() throws {
        #expect(RunsScreenshotStore(root: try makeRoot()).read(ref("ts-agent-Foo/app-run-9/shot.jpg")) == nil)
    }

    @Test(arguments: ["../outside.jpg", "ts-agent-Foo/../../outside.jpg", "/etc/hosts", "", "ts-agent-Foo/app-run-1/other.txt",
                      "ts-agent-Foo/app-run-1/step-.jpg", "ts-agent-Foo/app-run-1/step-1.png", "ts-agent-Foo/app-run-1/step-x.jpg"])
    func aPathThatLeavesTheRootOrIsNotAShotIsRefused(path: String) throws {
        let root = try makeRoot()
        try Data("SECRET".utf8).write(to: root.deletingLastPathComponent().appendingPathComponent("outside.jpg"))
        #expect(RunsScreenshotStore(root: root).read(ref(path)) == nil)
    }

    @Test func aSymlinkOutOfTheRootIsRefused() throws {
        let root = try makeRoot()
        let secret = root.deletingLastPathComponent().appendingPathComponent("secret-\(UUID().uuidString).jpg")
        try Data("SECRET".utf8).write(to: secret)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("ts-agent-Foo/app-run-1/shot.jpg"),
                                                   withDestinationURL: secret)
        #expect(RunsScreenshotStore(root: root).read(ref("ts-agent-Foo/app-run-1/shot.jpg")) == nil)
    }

    @Test func anOversizedFileIsRefused() throws {
        let root = try makeRoot()
        try Data(count: 64).write(to: root.appendingPathComponent("ts-agent-Foo/app-run-1/shot.jpg"))
        #expect(RunsScreenshotStore(root: root, maxBytes: 32).read(ref("ts-agent-Foo/app-run-1/shot.jpg")) == nil)
    }
}
