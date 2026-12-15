import Testing
import Foundation
@testable import EditRunKit

/// The archive is read back by the platform's own tools (`unzip`, `zipinfo`, `ditto`), the same reader family iOS and
/// SideStore use, so the bytes are judged by a real reader, not by this writer's own parser.
@Suite(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/unzip"))) struct ZipWriterTests {
    private func scratch() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ZipWriterTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func run(_ tool: String, _ args: [String]) throws -> (status: Int32, out: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private static let sample = Data((0..<5_000).map { UInt8($0 % 251) })

    private func writeSample(in dir: URL) throws -> URL {
        let exe = dir.appendingPathComponent("exe-source")
        try Self.sample.write(to: exe)
        let zip = dir.appendingPathComponent("out.zip")
        try ZipWriter.write([
            .directory("Payload/Café.app"),
            .file("Payload/Café.app/Café", url: exe, executable: true),
            .file("Payload/Café.app/Info.plist", data: Data("plist".utf8), executable: false),
            .file("Payload/Café.app/empty", data: Data(), executable: false),
        ], to: zip)
        return zip
    }

    @Test func crc32MatchesTheStandardCheckValue() {
        #expect(CRC32.checksum(Data("123456789".utf8)) == 0xCBF43926)
    }

    @Test func archiveIsValidToUnzip() throws {
        let zip = try writeSample(in: try scratch())
        let result = try run("/usr/bin/unzip", ["-t", zip.path])
        #expect(result.status == 0, "\(result.out)")
    }

    @Test func executableKeepsItsUnixModeAndPlainFilesDoNot() throws {
        let zip = try writeSample(in: try scratch())
        let listing = try run("/usr/bin/zipinfo", [zip.path]).out
        let lines = listing.split(separator: "\n").map(String.init)
        #expect(lines.contains { $0.hasPrefix("-rwxr-xr-x") && $0.contains("Café.app/Café") })
        #expect(lines.contains { $0.hasPrefix("-rw-r--r--") && $0.contains("Info.plist") })
        #expect(lines.contains { $0.hasPrefix("drwxr-xr-x") && $0.contains("Payload/Café.app/") })
    }

    @Test func dittoExtractsTheExactBytesUnderTheUTF8Name() throws {
        let dir = try scratch()
        let zip = try writeSample(in: dir)
        let out = dir.appendingPathComponent("out", isDirectory: true)
        let result = try run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path])
        #expect(result.status == 0, "\(result.out)")
        let exe = out.appendingPathComponent("Payload/Café.app/Café")
        #expect(try Data(contentsOf: exe) == Self.sample)
        #expect(try Data(contentsOf: out.appendingPathComponent("Payload/Café.app/Info.plist")) == Data("plist".utf8))
        let mode = try FileManager.default.attributesOfItem(atPath: exe.path)[.posixPermissions] as? Int
        #expect(mode == 0o755)
    }

    @Test func outputIsDeterministic() throws {
        let dir = try scratch()
        let first = try Data(contentsOf: try writeSample(in: dir))
        let second = try Data(contentsOf: try writeSample(in: dir))
        #expect(first == second)
    }

    @Test func replacesAnExistingArchiveAtTheDestination() throws {
        let dir = try scratch()
        let zip = dir.appendingPathComponent("out.zip")
        try Data(repeating: 7, count: 100_000).write(to: zip)
        try ZipWriter.write([.file("a", data: Data("x".utf8), executable: false)], to: zip)
        #expect(try run("/usr/bin/unzip", ["-t", zip.path]).status == 0)
    }

    // MARK: Entry names

    @Test(arguments: ["/etc/passwd", "../evil", "a/../../evil", "a/..", "bad\0name", "", "a\\b", "./a"])
    func unsafeEntryNamesAreRejectedBeforeAnythingIsWritten(name: String) throws {
        let dir = try scratch()
        let zip = dir.appendingPathComponent("out.zip")
        #expect(throws: ZipWriter.ZipError.invalidName(name)) {
            try ZipWriter.write([.file("ok.txt", data: Data("x".utf8), executable: false),
                                 .file(name, data: Data("x".utf8), executable: false)], to: zip)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    // MARK: Streaming and limits

    @Test func aFileLargerThanTheBufferRoundTripsThroughDitto() throws {
        let dir = try scratch()
        let big = dir.appendingPathComponent("big")
        let bytes = Data((0..<(ZipWriter.bufferSize * 2 + 4_321)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try bytes.write(to: big)
        let zip = dir.appendingPathComponent("out.zip")
        try ZipWriter.write([.file("big", url: big, executable: false)], to: zip)
        #expect(try run("/usr/bin/unzip", ["-tq", zip.path]).status == 0)
        let out = dir.appendingPathComponent("out", isDirectory: true)
        #expect(try run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path]).status == 0)
        #expect(try Data(contentsOf: out.appendingPathComponent("big")) == bytes)
    }

    @Test func theBufferIsAboutOneMegabyte() {
        #expect(ZipWriter.bufferSize == 1 << 20)
    }

    @Test func aFileOverThePerFileLimitIsRejectedAndLeavesNothing() throws {
        let dir = try scratch()
        let file = dir.appendingPathComponent("f")
        try Data(repeating: 1, count: 101).write(to: file)
        let zip = dir.appendingPathComponent("out.zip")
        #expect(throws: ZipWriter.ZipError.tooLarge("f")) {
            try ZipWriter.write([.file("f", url: file, executable: false)], to: zip,
                                limits: ZipLimits(maxFileBytes: 100, maxTotalBytes: 1_000))
        }
        #expect(!FileManager.default.fileExists(atPath: zip.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["f"])
    }

    @Test func entriesOverTheTotalLimitAreRejected() throws {
        let dir = try scratch()
        let zip = dir.appendingPathComponent("out.zip")
        let limits = ZipLimits(maxFileBytes: 100, maxTotalBytes: 150)
        #expect(throws: ZipWriter.ZipError.tooLarge("b")) {
            try ZipWriter.write([.file("a", data: Data(repeating: 1, count: 100), executable: false),
                                 .file("b", data: Data(repeating: 1, count: 60), executable: false)], to: zip, limits: limits)
        }
    }

    @Test func theExportLimitsStayBelowZip64() {
        #expect(ZipLimits.export.maxFileBytes == 200 * 1_024 * 1_024)
        #expect(ZipLimits.export.maxTotalBytes == 500 * 1_024 * 1_024)
        #expect(ZipLimits.export.maxTotalBytes < Int(UInt32.max))
    }

    // MARK: Sources are re-checked when read

    @Test func aSymlinkSourceIsRefusedAtReadTime() throws {
        let dir = try scratch()
        let target = dir.appendingPathComponent("target")
        try Data("secret".utf8).write(to: target)
        let link = dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let zip = dir.appendingPathComponent("out.zip")
        #expect(throws: ZipWriter.ZipError.unsupportedSource("link")) {
            try ZipWriter.write([.file("link", url: link, executable: false)], to: zip)
        }
        #expect(!FileManager.default.fileExists(atPath: zip.path))
    }

    @Test func aHardLinkedSourceIsRefusedAtReadTime() throws {
        let dir = try scratch()
        let target = dir.appendingPathComponent("target")
        try Data("secret".utf8).write(to: target)
        let linked = dir.appendingPathComponent("linked")
        try FileManager.default.linkItem(at: target, to: linked)
        let zip = dir.appendingPathComponent("out.zip")
        #expect(throws: ZipWriter.ZipError.unsupportedSource("linked")) {
            try ZipWriter.write([.file("linked", url: linked, executable: false)], to: zip)
        }
    }

    @Test func aFifoSourceIsRefusedWithoutBlocking() throws {
        let dir = try scratch()
        let fifo = dir.appendingPathComponent("fifo")
        #expect(mkfifo(fifo.path, 0o644) == 0)
        let zip = dir.appendingPathComponent("out.zip")
        #expect(throws: ZipWriter.ZipError.unsupportedSource("fifo")) {
            try ZipWriter.write([.file("fifo", url: fifo, executable: false)], to: zip)
        }
    }

    @Test func eachWriteUsesItsOwnPartialFile() throws {
        let dir = try scratch()
        let zip = dir.appendingPathComponent("out.zip")
        let missing = dir.appendingPathComponent("gone")
        // A failure removes only its own partial: a stranger's file beside the destination survives.
        let other = dir.appendingPathComponent("out.zip.partial")
        try Data("other export in flight".utf8).write(to: other)
        #expect(throws: (any Error).self) {
            try ZipWriter.write([.file("gone", url: missing, executable: false)], to: zip)
        }
        #expect(try Data(contentsOf: other) == Data("other export in flight".utf8))
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)) == ["out.zip.partial"])
    }

    @Test func cancellationStopsAWriteAndLeavesNothing() async throws {
        let dir = try scratch()
        let big = dir.appendingPathComponent("big")
        try Data(repeating: 1, count: ZipWriter.bufferSize * 3).write(to: big)
        let zip = dir.appendingPathComponent("out.zip")
        let task = Task.detached {
            while !Task.isCancelled { await Task.yield() }
            try ZipWriter.write([.file("big", url: big, executable: false)], to: zip)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: zip.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["big"])
    }
}
