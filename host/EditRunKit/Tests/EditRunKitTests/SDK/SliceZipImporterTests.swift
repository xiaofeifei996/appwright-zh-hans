import Foundation
import Testing
@testable import EditRunKit

/// "Import from a Mac": a slice zip goes through the same per-file checks as the download.
@Suite struct SliceZipImporterTests {
    private struct Session: AppleSessionProvider {
        func downloadCookie() async throws -> AppleDownloadCookie { throw SDKDownloadError.sessionExpired }
    }
    private struct Bytes: SDKIndexSource { let data: Data; func bytes() async throws -> Data { data } }
    private struct Space: FreeSpaceProvider { let bytes: Int; func availableBytes(at url: URL) throws -> Int { bytes } }

    private let dir: TempDir
    private let index: SDKIndex
    private let pin: SDKCatalog.Pin
    private var sdkRoot: URL { dir.url.appendingPathComponent("SDK") }
    private var installed: URL { sdkRoot.appendingPathComponent("iphoneos-99.0") }

    init() throws {
        dir = try TempDir("import")
        index = try SDKIndex.decode(SDKFixture.indexBytes())
        pin = SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: "99.0", indexSHA256: try SDKFixture.indexSHA256(), resourceName: "sample-index")
    }

    private func installer(freeSpace: Int = 1 << 40) throws -> SDKInstaller {
        SDKInstaller(loader: SDKIndexLoader(bundled: Bytes(data: try SDKFixture.indexBytes()), remote: nil, pin: pin),
                     session: Session(), transport: FixtureTransport(data: Data()), sdkRoot: sdkRoot, freeSpace: Space(bytes: freeSpace))
    }

    private func locator() -> SDKLocator {
        SDKLocator(sdkRoot: sdkRoot, bundleResources: dir.url.appendingPathComponent("App.app"), catalog: SDKCatalog.Catalog(pins: [pin]))
    }

    /// The fixture slice's files, read back out of the deflated fixture zip.
    private func sliceFiles() throws -> [String: Data] {
        let reader = try ZipReader(url: try zipURL("sample-slice"))
        var files: [String: Data] = [:]
        for entry in reader.entries { files[entry.name] = try reader.data(of: entry) }
        return files
    }

    private func zipURL(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: "zip", subdirectory: "Fixtures/SDKIndex"))
    }

    /// A stored zip written with the app's own ZipWriter.
    private func storedZip(_ files: [String: Data], name: String = "slice.zip") throws -> URL {
        let url = dir.url.appendingPathComponent(name)
        try ZipWriter.write(files.sorted { $0.key < $1.key }.map { .file($0.key, data: $0.value, executable: false) }, to: url)
        return url
    }

    private func expectInstalledTree() throws {
        for file in index.files {
            #expect(sha256Hex(try Data(contentsOf: installed.appendingPathComponent(file.path))) == file.sha256, "\(file.path)")
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: installed.appendingPathComponent("usr/lib/current").path) == "swift")
        #expect(locator().status(for: "iphoneos") == .installed(installed, version: "99.0", bytes: index.totals.installedBytes))
    }

    @Test func importsTheDeflatedZipMakeSDKSliceWrites() async throws {
        let report = try await installer().importSlice(from: try zipURL("sample-slice"))
        try expectInstalledTree()
        #expect(report.ignored.isEmpty)
    }

    @Test func importsAStoredZip() async throws {
        _ = try await installer().importSlice(from: try storedZip(try sliceFiles()))
        try expectInstalledTree()
    }

    @Test func rejectsATamperedFileAndInstallsNothing() async throws {
        var files = try sliceFiles()
        files["usr/lib/data.bin"] = Data(repeating: 0x41, count: files["usr/lib/data.bin"]!.count)
        await #expect(throws: SDKImportError.checksumMismatch("usr/lib/data.bin")) {
            try await installer().importSlice(from: try storedZip(files))
        }
        #expect(locator().status(for: "iphoneos") == .missing)
        #expect(!FileManager.default.fileExists(atPath: installed.path))
    }

    @Test func anEntryBiggerThanTheIndexAllowsIsRejectedBeforeItIsExpanded() throws {
        var files = try sliceFiles()
        let path = "usr/lib/data.bin"
        files[path] = Data(repeating: 0x41, count: files[path]!.count * 2 + (64 << 10))
        let sink = RecordingSink()
        #expect(throws: SliceZipImporter.Failure.oversized(path)) {
            _ = try SliceZipImporter(index: index).run(try ZipReader(url: try storedZip(files)), into: sink, progress: { _ in })
        }
        #expect(!sink.outputs.contains { $0.path == path }, "nothing of the oversized entry is written")
    }

    @Test func aCentralDirectoryBiggerThanTheLimitIsRejectedUnread() throws {
        let url = try storedZip(try sliceFiles())
        #expect(throws: ZipReader.Failure.tooLarge) {
            _ = try ZipReader(url: url, limits: ZipReader.Limits(maxEntries: 1 << 20, maxDirectoryBytes: 64))
        }
        #expect(throws: ZipReader.Failure.tooLarge) {
            _ = try ZipReader(url: url, limits: ZipReader.Limits(maxEntries: 1, maxDirectoryBytes: 1 << 20))
        }
    }

    @Test func aMissingFileIsNamed() async throws {
        var files = try sliceFiles()
        files["usr/lib/swift/Foo.swiftmodule"] = nil
        await #expect(throws: SDKImportError.missingFile("usr/lib/swift/Foo.swiftmodule")) {
            try await installer().importSlice(from: try storedZip(files))
        }
    }

    @Test func entriesOutsideTheIndexAreReportedNotWritten() async throws {
        var files = try sliceFiles()
        files["aa/evil.txt"] = Data("x".utf8)
        files["usr/lib/extra.dylib"] = Data("y".utf8)
        let url = try storedZip(files)
        // ZipWriter refuses unsafe names, so rename "aa/" to "../" in the bytes (the CRC covers data only).
        var bytes = try Data(contentsOf: url)
        while let range = bytes.range(of: Data("aa/evil.txt".utf8)) { bytes.replaceSubrange(range, with: Data("../evil.txt".utf8)) }
        try bytes.write(to: url)

        let report = try await installer().importSlice(from: url)
        #expect(Set(report.ignored) == ["../evil.txt", "usr/lib/extra.dylib"])
        #expect(!FileManager.default.fileExists(atPath: sdkRoot.appendingPathComponent("evil.txt").path))
        #expect(!FileManager.default.fileExists(atPath: installed.appendingPathComponent("usr/lib/extra.dylib").path))
        try expectInstalledTree()
    }

    @Test func aFileThatIsNotAZipIsRejected() async throws {
        let url = dir.url.appendingPathComponent("notes.zip")
        try Data("not a zip at all".utf8).write(to: url)
        await #expect(throws: SDKImportError.notASliceZip) { try await installer().importSlice(from: url) }
    }

    @Test func aTruncatedZipIsRejected() async throws {
        let full = try Data(contentsOf: try zipURL("sample-slice"))
        let url = dir.url.appendingPathComponent("cut.zip")
        try full.prefix(full.count / 2).write(to: url)
        await #expect(throws: SDKImportError.notASliceZip) { try await installer().importSlice(from: url) }
    }

    @Test func checksStorageBeforeWriting() async throws {
        await #expect(throws: SDKImportError.insufficientStorage(needed: index.totals.installedBytes, available: 5)) {
            try await installer(freeSpace: 5).importSlice(from: try zipURL("sample-slice"))
        }
    }

    @Test func theDeclaredVersionComesFromTheSlicesSettings() throws {
        #expect(try SliceZipVersion.declared(by: try zipURL("sample-slice")) == "99.0")
    }

    @Test func aZipThatIsNotASliceDeclaresNoVersion() throws {
        let url = dir.url.appendingPathComponent("notes.zip")
        try Data("not a zip at all".utf8).write(to: url)
        #expect(throws: SDKImportError.notASliceZip) { try SliceZipVersion.declared(by: url) }
        let plain = try storedZip(["a.txt": Data("x".utf8)], name: "plain.zip")
        #expect(throws: SDKImportError.notASliceZip) { try SliceZipVersion.declared(by: plain) }
    }
}
