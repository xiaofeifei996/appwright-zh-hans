import Testing
import Foundation
@testable import EditRunKit

@Suite struct ProjectZipExtractorTests {
    private let dir: URL
    private var destination: URL { dir.appendingPathComponent("out") }
    private let small = ImportLimits(maxCompressedBytes: 1 << 20, maxEntries: 10, maxExtractedBytes: 64 << 10)

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ProjectZipExtractorTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: dir) }

    /// Extracts and expects `error`, then checks nothing was left behind next to the destination.
    private func expectRefused(_ zip: HostileZip, _ error: ProjectZipError, limits: ImportLimits? = nil) throws {
        defer { cleanUp() }
        let url = try zip.write(in: dir)
        #expect(throws: error) { try ProjectZipExtractor.extract(zip: url, to: destination, limits: limits ?? small) }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["in.zip"])
    }

    @Test func aValidZipExtractsByteForByte() throws {
        defer { cleanUp() }
        var zip = HostileZip()
        zip.add(.init(name: "App/", mode: 0o040755))
        zip.file("App/App.swift", "@main struct A {}")
        zip.add(.init(name: "App/Assets/big.bin", data: Array(repeating: 7, count: 20_000), deflate: true))
        let url = try zip.write(in: dir)
        try ProjectZipExtractor.extract(zip: url, to: destination, limits: small)
        #expect(try Data(contentsOf: destination.appendingPathComponent("App/App.swift")) == Data("@main struct A {}".utf8))
        #expect(try Data(contentsOf: destination.appendingPathComponent("App/Assets/big.bin")) == Data(repeating: 7, count: 20_000))
    }

    @Test func macOSMetadataIsDroppedSilently() throws {
        defer { cleanUp() }
        var zip = HostileZip()
        zip.file("App/A.swift")
        zip.file("__MACOSX/App/._A.swift")
        zip.file("App/._A.swift")
        zip.file("App/.DS_Store")
        try ProjectZipExtractor.extract(zip: try zip.write(in: dir), to: destination, limits: small)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["App"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.appendingPathComponent("App").path) == ["A.swift"])
    }

    @Test(arguments: ["../x.swift", "/abs.swift", "a/../../x.swift", "a/./b.swift", "a//b.swift", "a\\..\\b.swift"])
    func traversalIsRefused(name: String) throws {
        var zip = HostileZip()
        zip.file("ok.swift")
        zip.file(name)
        try expectRefused(zip, .unsafePath(name))
    }

    @Test func aNulInANameIsRefused() throws {
        var zip = HostileZip()
        zip.file("a\0b.swift")
        try expectRefused(zip, .unsafePath("a\0b.swift"))
    }

    @Test func aSymlinkIsRefused() throws {
        var zip = HostileZip()
        zip.add(.init(name: "link", data: Array("/etc/passwd".utf8), mode: 0o120777))
        try expectRefused(zip, .symlink("link"))
    }

    @Test func anEncryptedEntryIsRefused() throws {
        var zip = HostileZip()
        zip.add(.init(name: "secret.swift", data: Array("x".utf8), flags: 1))
        try expectRefused(zip, .encrypted("secret.swift"))
    }

    @Test func tooManyEntriesAreRefused() throws {
        var zip = HostileZip()
        for i in 0..<11 { zip.file("f\(i).swift") }
        try expectRefused(zip, .tooManyEntries)
    }

    @Test func aBombStopsAtTheExtractedCapWhileInflating() throws {
        var zip = HostileZip()
        zip.add(.init(name: "bomb.bin", data: Array(repeating: 0, count: 1 << 20), deflate: true))
        try expectRefused(zip, .extractedTooLarge("bomb.bin"))
    }

    @Test func theCapCountsAcrossEntries() throws {
        var zip = HostileZip()
        for i in 0..<3 { zip.add(.init(name: "f\(i).bin", data: Array(repeating: 1, count: 30 << 10), deflate: true)) }
        try expectRefused(zip, .extractedTooLarge("f2.bin"))
    }

    @Test func aDeclaredSizeSmallerThanTheInflatedSizeIsRefused() throws {
        var zip = HostileZip()
        zip.add(.init(name: "liar.bin", data: Array(repeating: 0, count: 4096), deflate: true, declaredSize: 16))
        try expectRefused(zip, .corrupt("liar.bin"))
    }

    @Test func anArchiveOverTheCompressedCapIsRefused() throws {
        var zip = HostileZip()
        zip.add(.init(name: "big.bin", data: Array(repeating: 9, count: 2048)))
        try expectRefused(zip, .archiveTooLarge, limits: ImportLimits(maxCompressedBytes: 1024, maxEntries: 10, maxExtractedBytes: 1 << 20))
    }

    @Test func caseInsensitiveDuplicatesAreRefused() throws {
        var zip = HostileZip()
        zip.file("App/A.swift")
        zip.file("app/a.swift")
        try expectRefused(zip, .duplicateEntry("app/a.swift"))
    }

    @Test func aFileAndAFolderAtTheSamePathAreRefused() throws {
        var zip = HostileZip()
        zip.file("App")
        zip.file("App/A.swift")
        try expectRefused(zip, .duplicateEntry("App/A.swift"))
    }

    @Test func notAZipIsRefused() throws {
        defer { cleanUp() }
        let url = dir.appendingPathComponent("in.zip")
        try Data("hello".utf8).write(to: url)
        #expect(throws: ProjectZipError.notAZip) { try ProjectZipExtractor.extract(zip: url, to: destination, limits: small) }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func aTooDeepPathIsRefused() throws {
        var zip = HostileZip()
        let deep = Array(repeating: "d", count: ProjectZipExtractor.maxPathComponents + 1).joined(separator: "/")
        zip.file(deep)
        try expectRefused(zip, .unsafePath(deep))
    }

    @Test func aTooLongPathIsRefused() throws {
        var zip = HostileZip()
        let long = String(repeating: "a", count: ProjectZipExtractor.maxPathBytes + 1)
        zip.file(long)
        try expectRefused(zip, .unsafePath(long))
    }

    @Test func namesThatFoldToTheSameFileAreDuplicates() throws {
        var zip = HostileZip()
        zip.file("App/\u{3C3}.swift")
        zip.file("App/\u{3C2}.swift")
        try expectRefused(zip, .duplicateEntry("App/\u{3C2}.swift"))
    }

    @Test func theStandardLimitsMatchTheSpec() {
        #expect(ImportLimits.standard == ImportLimits(maxCompressedBytes: 25 << 20, maxEntries: 10_000, maxExtractedBytes: 150 << 20))
    }
}
