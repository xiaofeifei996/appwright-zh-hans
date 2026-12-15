import Foundation
import Testing
@testable import EditRunKit

@Suite struct PackageArchiveTests {
    let dir: URL
    var destination: URL { dir.appendingPathComponent("out") }

    init() throws { dir = try makeScratchDirectory() }

    private func extract(_ tar: [UInt8], limits: PackageLimits = .standard) throws -> PackageExtraction {
        let archive = try writeArchive(GzipBuilder.tarGz(tar), in: dir)
        return try PackageArchive.extract(archive: archive, to: destination, limits: limits)
    }

    private func expectFailure(_ tar: [UInt8], limits: PackageLimits = .standard, sourceLocation: SourceLocation = #_sourceLocation,
                               _ matches: (PackageArchiveError) -> Bool) {
        do { _ = try extract(tar, limits: limits); Issue.record("extracted", sourceLocation: sourceLocation) }
        catch let error as PackageArchiveError { #expect(matches(error), "wrong error: \(error)", sourceLocation: sourceLocation) }
        catch { Issue.record("unexpected \(error)", sourceLocation: sourceLocation) }
        #expect(!FileManager.default.fileExists(atPath: destination.path), "a failed extraction left a destination",
                sourceLocation: sourceLocation)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        #expect(leftovers.allSatisfy { $0 == "a.tar.gz" }, "left \(leftovers)", sourceLocation: sourceLocation)
    }

    @Test func extractsFilesAndStripsTheSingleTopLevelDirectory() throws {
        var tar = TarBuilder()
        tar.add("repo-1.0.0/", kind: .directory)
        tar.add("repo-1.0.0/Package.swift", "// manifest")
        tar.add("repo-1.0.0/Sources/Kit/Kit.swift", "public let x = 1")
        let result = try extract(tar.finished())
        #expect(listFiles(destination) == ["Package.swift", "Sources/Kit/Kit.swift"])
        #expect(try String(contentsOf: destination.appendingPathComponent("Sources/Kit/Kit.swift"), encoding: .utf8) == "public let x = 1")
        #expect(result.skipped.isEmpty)
    }

    @Test func aGlobalPaxHeaderYieldsTheCommitAndIsNotAnEntry() throws {
        var tar = TarBuilder()
        tar.addPax(["comment": "0123456789abcdef0123456789abcdef01234567"], global: true)
        tar.add("repo-1.0.0/", kind: .directory)
        tar.add("repo-1.0.0/a.swift", "x")
        let result = try extract(tar.finished())
        #expect(result.commit == "0123456789abcdef0123456789abcdef01234567")
        #expect(listFiles(destination) == ["a.swift"])
    }

    @Test func aPaxPathOverridesTheShortName() throws {
        let long = "repo-1.0.0/Sources/" + String(repeating: "deep/", count: 30) + "File.swift"
        var tar = TarBuilder()
        tar.add("repo-1.0.0/", kind: .directory)
        tar.addPax(["path": long])
        tar.add("truncated-name", "body")
        _ = try extract(tar.finished())
        #expect(listFiles(destination) == [String(long.dropFirst("repo-1.0.0/".count))])
    }

    @Test func aUstarPrefixIsJoinedToTheName() throws {
        var tar = TarBuilder()
        tar.add("repo-1.0.0/", kind: .directory)
        tar.add("File.swift", "x", prefix: "repo-1.0.0/Sources/Kit")
        _ = try extract(tar.finished())
        #expect(listFiles(destination) == ["Sources/Kit/File.swift"])
    }

    @Test func rejectsPathTraversalAndAbsolutePaths() {
        for path in ["repo-1.0.0/../evil", "repo-1.0.0/a/../../evil", "/etc/passwd", "repo-1.0.0//x", "repo-1.0.0/a/./b"] {
            var tar = TarBuilder()
            tar.add("repo-1.0.0/", kind: .directory)
            tar.add(path, "x")
            expectFailure(tar.finished()) { if case .unsafePath = $0 { true } else { false } }
        }
    }

    @Test func rejectsAPaxPathThatEscapes() {
        var tar = TarBuilder()
        tar.addPax(["path": "repo-1.0.0/../../evil"])
        tar.add("a", "x")
        expectFailure(tar.finished()) { if case .unsafePath = $0 { true } else { false } }
    }

    @Test func rejectsMoreThanOneTopLevelDirectory() {
        var tar = TarBuilder()
        tar.add("one/a.swift", "x")
        tar.add("two/b.swift", "y")
        expectFailure(tar.finished()) { $0 == .badLayout }
    }

    @Test func symlinksHardLinksAndDevicesAreSkippedNotWritten() throws {
        var tar = TarBuilder()
        tar.add("repo-1.0.0/", kind: .directory)
        tar.add("repo-1.0.0/link", kind: .symlink, linkName: "/etc/passwd")
        tar.add("repo-1.0.0/hard", kind: .hardLink, linkName: "repo-1.0.0/a.swift")
        tar.add("repo-1.0.0/dev", kind: .character)
        tar.add("repo-1.0.0/blk", kind: .block)
        tar.add("repo-1.0.0/fifo", kind: .fifo)
        tar.add("repo-1.0.0/a.swift", "x")
        let result = try extract(tar.finished())
        #expect(listFiles(destination) == ["a.swift"])
        #expect(Set(result.skipped) == ["link", "hard", "dev", "blk", "fifo"])
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: destination.appendingPathComponent("link").path)) == nil)
    }

    @Test func aSymlinkNamedLikeADirectoryCannotRedirectALaterWrite() throws {
        var tar = TarBuilder()
        tar.add("repo-1.0.0/", kind: .directory)
        tar.add("repo-1.0.0/out", kind: .symlink, linkName: dir.path)
        tar.add("repo-1.0.0/out/escaped.txt", "x")
        _ = try extract(tar.finished())
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("escaped.txt").path))
    }

    @Test func gnuLongNamesAreRejected() {
        var tar = TarBuilder()
        tar.add("././@LongLink", "repo-1.0.0/very/long", kind: .gnuLongName, magic: Array("ustar ".utf8) + [0x20, 0])
        tar.add("x", "body", magic: Array("ustar ".utf8) + [0x20, 0])
        expectFailure(tar.finished()) { if case .unsupportedTar = $0 { true } else { false } }
    }

    @Test func aCorruptTarChecksumFails() {
        var tar = TarBuilder()
        tar.add("repo-1.0.0/a.swift", "x", corruptChecksum: true)
        expectFailure(tar.finished()) { if case .badTar = $0 { true } else { false } }
    }

    @Test func base256SizesAreRejected() {
        var tar = TarBuilder()
        tar.addRawSize("repo-1.0.0/a.swift", sizeField: [0x80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10, 0])
        expectFailure(tar.finished()) { if case .unsupportedTar = $0 { true } else { false } }
    }

    @Test func aTruncatedTarFails() {
        var tar = TarBuilder()
        tar.add("repo-1.0.0/a.swift", String(repeating: "x", count: 2000))
        let cut = Array(tar.finished().prefix(512 + 700))
        expectFailure(cut) { $0 == .truncated }
    }

    @Test func aDecompressionBombStopsAtTheCap() throws {
        var tar = TarBuilder()
        tar.add("repo-1.0.0/big.bin", [UInt8](repeating: 0, count: 3 << 20))
        let limits = PackageLimits(compressedBytes: 25 << 20, extractedBytes: 1 << 20, entries: 100)
        let archive = try writeArchive(GzipBuilder.tarGz(tar.finished()), in: dir)
        #expect((try Data(contentsOf: archive)).count < 100_000, "the bomb must be small on disk")
        do { _ = try PackageArchive.extract(archive: archive, to: destination, limits: limits); Issue.record("extracted a bomb") }
        catch let error as PackageArchiveError { #expect(error == .tooLarge) }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func tooManyEntriesFail() {
        var tar = TarBuilder()
        tar.add("repo-1.0.0/", kind: .directory)
        for i in 0..<11 { tar.add("repo-1.0.0/f\(i).swift", "x") }
        expectFailure(tar.finished(), limits: PackageLimits(compressedBytes: 25 << 20, extractedBytes: 150 << 20, entries: 10)) {
            $0 == .tooManyEntries
        }
    }

    @Test func anArchiveOverTheCompressedCapFailsBeforeReading() throws {
        let archive = try writeArchive(GzipBuilder.tarGz(TarBuilder().finished()), in: dir)
        #expect(throws: PackageArchiveError.tooLarge) {
            try PackageArchive.extract(archive: archive, to: destination,
                                       limits: PackageLimits(compressedBytes: 10, extractedBytes: 1 << 20, entries: 10))
        }
    }

    @Test func aWrongCrcOrSizeFails() throws {
        var tar = TarBuilder()
        tar.add("repo-1.0.0/a.swift", "x")
        let raw = tar.finished()
        for gz in [GzipBuilder.gzip(raw, crc: 1), GzipBuilder.gzip(raw, size: 7)] {
            let archive = try writeArchive(gz, in: dir)
            #expect(throws: PackageArchiveError.self) { try PackageArchive.extract(archive: archive, to: destination) }
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
    }

    @Test func notGzipAndAppendedMembersAreRejected() throws {
        let junk = try writeArchive(Array("not gzip at all".utf8), in: dir, name: "j.tar.gz")
        #expect(throws: PackageArchiveError.notGzip) { try PackageArchive.extract(archive: junk, to: destination) }
        var tar = TarBuilder()
        tar.add("repo-1.0.0/a.swift", "x")
        var other = TarBuilder()
        other.add("repo-1.0.0/b.swift", "different")
        let two = try writeArchive(GzipBuilder.tarGz(tar.finished()) + GzipBuilder.tarGz(other.finished()), in: dir, name: "t.tar.gz")
        #expect(throws: PackageArchiveError.self) { try PackageArchive.extract(archive: two, to: destination) }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test func gzipHeaderExtrasAndNamesAreSkipped() throws {
        var tar = TarBuilder()
        tar.add("repo-1.0.0/a.swift", "x")
        let archive = try writeArchive(GzipBuilder.gzip(tar.finished(), extraHeader: [1, 2, 3, 4], name: "repo.tar"), in: dir)
        _ = try PackageArchive.extract(archive: archive, to: destination)
        #expect(listFiles(destination) == ["a.swift"])
    }

    @Test func aRealBsdtarPaxArchiveExtracts() throws {
        let url = try #require(Bundle.module.url(forResource: "bsdtar-pax", withExtension: "tar.gz", subdirectory: "Fixtures/Packages"))
        let result = try PackageArchive.extract(archive: url, to: destination)
        #expect(listFiles(destination).contains("Package.swift"))
        #expect(listFiles(destination).contains { $0.hasPrefix("Sources/") && $0.hasSuffix("LongNamedFile.swift") })
        _ = result
    }

    @Test func extractingOverAnExistingDestinationReplacesItAtomically() throws {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try "old".write(to: destination.appendingPathComponent("stale.txt"), atomically: true, encoding: .utf8)
        var tar = TarBuilder()
        tar.add("repo-1.0.0/a.swift", "x")
        _ = try extract(tar.finished())
        #expect(listFiles(destination) == ["a.swift"])
    }

    // MARK: Pax records

    @Test func aPaxRecordWhoseLengthOverflowsIsRejectedInsteadOfTrapping() {
        let body = Array("6 a=b\n9223372036854775807 path=x\n".utf8)
        #expect(throws: PackageArchiveError.self) { try TarReader.parsePax(body) }
    }

    @Test(arguments: ["0 a=b\n", "-5 a=b\n", "99 a=b\n", "3 a=b\n", "7 a=b\n"])
    func aPaxRecordWithALengthThatDoesNotMatchItsBodyIsRejected(record: String) {
        #expect(throws: PackageArchiveError.self) { try TarReader.parsePax(Array(record.utf8)) }
    }

    @Test func wellFormedPaxRecordsStillParse() throws {
        let records = try TarReader.parsePax(Array("6 a=b\n11 path=xy\n".utf8))
        #expect(records == ["a": "b", "path": "xy"])
    }
}
