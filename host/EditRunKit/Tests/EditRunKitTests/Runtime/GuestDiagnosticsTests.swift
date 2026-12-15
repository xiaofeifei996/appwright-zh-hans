import Foundation
import Testing
@testable import EditRunKit

@Suite struct GuestDiagnosticsTests {
    private func entries(_ count: Int, width: Int = 0) -> String {
        (1...count).map { i in
            let pad = width > 0 ? " " + String(repeating: "x", count: width) : ""
            return "12:00:00.\(String(format: "%03d", i % 1000)) info [fixture.todo/app] line \(i)\(pad)"
        }.joined(separator: "\n") + "\n"
    }

    private func section(oslog: String? = nil, hangs: String? = nil, memory: String? = nil) throws -> String {
        let diagnostics = try #require(GuestDiagnostics.parse(oslog: oslog.map { Data($0.utf8) }, hangs: hangs.map { Data($0.utf8) },
                                                              memory: memory.map { Data($0.utf8) }))
        return AgentAppRunResultText.logsSection(diagnostics)
    }

    @Test func fortyOneEntriesShowTheLastForty() throws {
        let text = try section(oslog: entries(41))
        #expect(text.hasPrefix("Logs: 41 entries (showing 40)\n"))
        #expect(!text.contains("line 1 ") && !text.contains("line 1\n"))
        #expect(text.contains("line 2\n"))
        #expect(text.contains("line 41"))
    }

    @Test func theTailStopsAt2KBOnWholeLines() throws {
        let text = try section(oslog: entries(30, width: 100))
        let shown = text.split(separator: "\n").dropFirst()
        #expect(shown.joined(separator: "\n").utf8.count <= 2048)
        #expect(shown.allSatisfy { $0.hasSuffix(String(repeating: "x", count: 100)) })   // no line cut
        #expect(shown.last?.contains("line 30 ") == true)
        #expect(text.hasPrefix("Logs: 30 entries (showing \(shown.count))\n"))
    }

    @Test func noEntriesSaysSo() throws {
        #expect(try section(oslog: "", memory: "baseline 1\npeak 1\n").hasPrefix("Logs: 0 entries"))
    }

    @Test func anUnavailableStoreIsReported() throws {
        let text = try section(oslog: "oslog unavailable: The operation couldn't be completed.\n")
        #expect(text.hasPrefix("Logs: Logger unavailable (The operation couldn't be completed.)"))
    }

    @Test func aTruncatedLogSaysSoAndDoesNotCountTheMarker() throws {
        let text = try section(oslog: entries(3) + "[oslog truncated at 64 KB]\n")
        #expect(text.hasPrefix("Logs: 3+ entries (showing 3, the log was cut at 64 KB)\n"))
    }

    @Test func hangsAreCountedAndTheLongestShownAtOneDecimal() throws {
        let frames = (0..<12).map { "\($0) Fixture 0x1\($0) frame\($0) + 4" }.joined(separator: "\n")
        let text = try section(hangs: "hang 2100\n0 a 0x1 x + 1\nhang 2468\n\(frames)\n")
        #expect(text.contains("hangs: 2, longest 2.5 s\n"))
        #expect(text.contains("frame7 + 4"))
        #expect(!text.contains("frame8 + 4"))   // at most 8 frames
        #expect(!text.contains("0 a 0x1 x + 1"))  // the longest hang's frames only
    }

    @Test func anOngoingHangSaysTheAppIsStillHung() throws {
        #expect(try section(hangs: "hang 4200 ongoing\n0 a 0x1 x + 1\n").contains("hangs: 1, longest 4.2 s (still hung when read)"))
    }

    @Test func thePeakIsShownInMegabytesOverLaunch() throws {
        let text = try section(memory: "baseline \(100 << 20)\npeak \(280 << 20)\n")
        #expect(text.contains("memory: peak +180 MB over launch"))
    }

    @Test func malformedFilesAreIgnored() throws {
        #expect(GuestDiagnostics.parse(oslog: nil, hangs: Data("garbage\nhang x\n".utf8), memory: Data("peak abc".utf8)) == nil)
        #expect(GuestDiagnostics.parse(oslog: nil, hangs: nil, memory: Data("baseline 9\npeak 3\n".utf8)) == nil)
        #expect(GuestDiagnostics.parse(oslog: nil, hangs: nil, memory: nil) == nil)
        let parsed = try #require(GuestDiagnostics.parse(oslog: Data([0xff, 0xfe, 0x0a]), hangs: Data("hang -5\n".utf8), memory: nil))
        #expect(parsed.hangs.isEmpty)
        #expect(parsed.logCount == 1)
    }

    @Test func readingAFolderWithoutDiagnosticsGivesNil() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: container) }
        let directory = GuestCaptureLocation.directory(container: container, runId: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(GuestDiagnostics.read(captureDirectory: directory) == nil)
        try Data("baseline 1\npeak \(1 + (5 << 20))\n".utf8).write(to: directory.appendingPathComponent("memory.txt"))
        try Data("hang 2000\n".utf8).write(to: directory.appendingPathComponent("hangs.txt"))
        let read = try #require(GuestDiagnostics.read(captureDirectory: directory))
        #expect(read.peakDeltaBytes == 5 << 20)
        #expect(read.hangs.count == 1)
    }

    @Test func anOversizedLogIsNotRead() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent("diag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: container) }
        let directory = GuestCaptureLocation.directory(container: container, runId: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 0x61, count: 200 * 1024).write(to: directory.appendingPathComponent("oslog.txt"))
        #expect(GuestDiagnostics.read(captureDirectory: directory) == nil)
    }
}
