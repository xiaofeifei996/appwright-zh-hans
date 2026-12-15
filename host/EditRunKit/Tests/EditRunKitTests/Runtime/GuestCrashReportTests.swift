import Foundation
import Testing
@testable import EditRunKit

@Suite struct GuestCrashParserTests {
    func data(_ text: String) -> Data { Data(text.utf8) }

    let segv = """
    osw-crash 1
    kind signal
    signal 11 SIGSEGV
    addr 0x10
    frames
    0   probe   0x1 crash_null + 8
    1   probe   0x2 main + 20
    end

    """

    @Test func aSignalRecordGivesTheSignalAddressAndFrames() throws {
        let report = try #require(GuestCrashParser.parse(crash: data(segv), log: nil))
        #expect(report.kind == .signal)
        #expect(report.signal == 11)
        #expect(report.name == "SIGSEGV")
        #expect(report.faultAddress == "0x10")
        #expect(report.frames == ["0   probe   0x1 crash_null + 8", "1   probe   0x2 main + 20"])
        #expect(report.summary.reasonLine == "SIGSEGV at 0x10")
    }

    @Test func anExceptionRecordUnescapesItsReason() throws {
        let text = "osw-crash 1\nkind exception\nname NSInvalidArgumentException\nreason bad\\nthing\nframes\n0 a\nend\n"
        let report = try #require(GuestCrashParser.parse(crash: data(text), log: nil))
        #expect(report.kind == .exception)
        #expect(report.reason == "bad\nthing")
        #expect(report.summary.reasonLine == "NSInvalidArgumentException: bad\nthing")
    }

    @Test func backslashesAndNewlinesInNameAndReasonRoundTripExactly() throws {
        let name = "My\\nError\nName"
        let reason = "C:\\new\\folder\r\nline two \\"
        let text = GuestCrashRecordWriter.exceptionRecord(name: name, reason: reason, frames: ["0 a"])
        let report = try #require(GuestCrashParser.parse(crash: data(text), log: nil))
        #expect(report.name == name)
        #expect(report.reason == reason)
        #expect(report.frames == ["0 a"])
    }

    @Test func aNewlineInTheNameCannotInjectARecordLine() throws {
        let text = GuestCrashRecordWriter.exceptionRecord(name: "E\nkind signal\nreason injected", reason: "r", frames: [])
        let report = try #require(GuestCrashParser.parse(crash: data(text), log: nil))
        #expect(report.kind == .exception)
        #expect(report.reason == "r")
    }

    @Test func theExceptionWinsOverTheAbortThatFollowsIt() throws {
        let abort = "osw-crash 1\nkind signal\nsignal 6 SIGABRT\naddr 0x0\nframes\n0 x\nend\n"
        let exception = "osw-crash 1\nkind exception\nname E\nreason r\nframes\n0 y\nend\n"
        let report = try #require(GuestCrashParser.parse(crash: data(exception + abort), log: nil))
        #expect(report.kind == .exception)
        #expect(report.frames == ["0 y"])
    }

    @Test func aRecordWithoutEndIsStillUsedAndFramesAreCapped() throws {
        var text = "osw-crash 1\nkind signal\nsignal 11 SIGSEGV\naddr 0x0\nframes\n"
        for i in 0..<100 { text += "\(i) frame\n" }
        let report = try #require(GuestCrashParser.parse(crash: data(text), log: nil))
        #expect(report.kind == .signal)
        #expect(report.frames.count == GuestCrashReport.maxFrames)
        #expect(report.summary.frames.count == GuestCrashReport.summaryFrames)
    }

    @Test func bothFilesMissingGivesNoReport() {
        #expect(GuestCrashParser.parse(crash: nil, log: nil) == nil)
        #expect(GuestCrashParser.parse(crash: Data(), log: Data()) == nil)
    }

    @Test func aLogWithoutACrashRecordGivesAnUnknownKindReport() throws {
        let report = try #require(GuestCrashParser.parse(crash: nil, log: data("hello\nworld\n")))
        #expect(report.kind == .unknown)
        #expect(report.logTail == "hello\nworld")
    }

    @Test func garbageBytesNeverCrashTheParser() {
        let garbage = Data([0xFF, 0xFE, 0x00, 0x80, 0xC3, 0x28, 0x0A, 0x6B])
        #expect(GuestCrashParser.parse(crash: garbage, log: garbage) != nil)
        let noisy = data("osw-crash 1\nkind bogus\nsignal x\n\u{0}\nframes\n")
        #expect(GuestCrashParser.parse(crash: noisy, log: nil) == nil)
    }

    @Test func aSwiftTrapTakesItsReasonFromTheLog() throws {
        let trap = "osw-crash 1\nkind signal\nsignal 5 SIGTRAP\naddr 0x1\nframes\nend\n"
        let log = "booting\nmain/App.swift:3: Fatal error: Unexpectedly found nil while unwrapping\n"
        let report = try #require(GuestCrashParser.parse(crash: data(trap), log: data(log)))
        #expect(report.reason == "Fatal error: Unexpectedly found nil while unwrapping")
        #expect(report.summary.reasonLine == "Fatal error: Unexpectedly found nil while unwrapping (SIGTRAP)")
    }

    @Test func aSegfaultDoesNotBorrowAReasonFromTheLog() throws {
        let report = try #require(GuestCrashParser.parse(crash: data(segv), log: data("Fatal error: old\n")))
        #expect(report.reason.isEmpty)
    }

    @Test func theTruncationMarkerIsFlagged() throws {
        let report = try #require(GuestCrashParser.parse(crash: data(segv), log: data("x\n[output truncated at 1 MB]\n")))
        #expect(report.logTruncated)
    }
}

@Suite struct GuestLogTailTests {
    @Test func keepsTheLast40Lines() {
        let lines = (1...41).map { "line \($0)" }
        let tail = GuestLogTail.tail(Data((lines.joined(separator: "\n") + "\n").utf8))
        #expect(tail.split(separator: "\n").count == 40)
        #expect(tail.hasPrefix("line 2\n"))
        #expect(tail.hasSuffix("line 41"))
    }

    @Test func keepsAtMost4KBOfOneLongLine() {
        let tail = GuestLogTail.tail(Data(String(repeating: "a", count: 10_000).utf8))
        #expect(tail.utf8.count == GuestLogTail.maxBytes)
    }

    @Test func neverCutsInsideAMultiByteCharacter() {
        let text = String(repeating: "é", count: 3000)  // 2 bytes each
        let tail = GuestLogTail.tail(Data(text.utf8))
        #expect(!tail.contains("\u{FFFD}"))
        #expect(tail.utf8.count <= GuestLogTail.maxBytes)
        #expect(tail.allSatisfy { $0 == "é" })
    }

    @Test func anEmptyLogHasAnEmptyTail() {
        #expect(GuestLogTail.tail(Data()) == "")
    }
}

@Suite struct GuestCrashPresentationTests {
    @Test func copyTextHasTheReasonFramesAndLog() {
        let report = GuestCrashReport(kind: .signal, signal: 11, name: "SIGSEGV", faultAddress: "0x0",
                                      frames: ["0 a", "1 b"], logTail: "boom")
        let text = GuestCrashPresentation.copyText(report)
        #expect(text.contains("SIGSEGV at 0x0"))
        #expect(text.contains("0 a\n1 b"))
        #expect(text.contains("boom"))
    }

    @Test func anEmptyLogSaysNoOutputWasCaptured() {
        let text = GuestCrashPresentation.copyText(GuestCrashReport(kind: .unknown, reason: "x"))
        #expect(text.contains(GuestCrashPresentation.noOutput))
    }

    @Test func theCaptureLocationIsUnderTheContainersLogs() {
        let dir = GuestCaptureLocation.directory(container: URL(fileURLWithPath: "/c"), runId: "r1")
        #expect(dir.path == "/c/Library/Logs/Appwright/r1")
    }
}

@Suite struct GuestCapturePruneTests {
    @Test func keepsOnlyTheNewestLaunchFolders() throws {
        let container = FileManager.default.temporaryDirectory.appendingPathComponent("prune-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: container) }
        for n in 0..<8 {
            let dir = GuestCaptureLocation.directory(container: container, runId: "run\(n)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(1000 + n))], ofItemAtPath: dir.path)
        }
        GuestCaptureLocation.prune(container: container, keeping: 5)
        let left = try FileManager.default.contentsOfDirectory(atPath: GuestCaptureLocation.root(container: container).path).sorted()
        #expect(left == ["run3", "run4", "run5", "run6", "run7"])
    }

    @Test func aMissingRootIsFine() {
        GuestCaptureLocation.prune(container: URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString)"))
    }

    /// The vendored writer (patch P-09) and the host reader must agree on the capture root, or crash capture
    /// silently reads an empty folder.
    @Test func theVendoredWriterUsesTheHostsCaptureRoot() throws {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: dir.appendingPathComponent("vendor/LiveContainer").path) {
            let parent = dir.deletingLastPathComponent()
            try #require(parent != dir, "repo root not found above \(#filePath)")
            dir = parent
        }
        let writer = try String(contentsOf: dir.appendingPathComponent("vendor/LiveContainer/LiveContainer/LCBootstrap.m"), encoding: .utf8)
        let root = GuestCaptureLocation.root(container: URL(fileURLWithPath: "/c")).path.replacingOccurrences(of: "/c/", with: "/")
        #expect(writer.contains("\(root)/%@"))
    }
}
