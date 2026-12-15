import XCTest
import Foundation

/// Runs the C capture core in a real child process that crashes on purpose, then reads what it left behind.
final class GuestCaptureProbeTests: XCTestCase {
    private struct Result {
        let status: Int32
        let reason: Process.TerminationReason
        let crash: String
        let log: Data
        let hangs: String?
        let memory: String?
    }

    private func runProbe(_ mode: String) throws -> Result {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("osw-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("GuestCaptureProbe")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: probe.path), "probe not built")
        let process = Process()
        process.executableURL = probe
        process.arguments = [dir.path, mode]
        try process.run()
        process.waitUntilExit()
        let crash = (try? String(contentsOf: dir.appendingPathComponent("crash.txt"), encoding: .utf8)) ?? ""
        let log = (try? Data(contentsOf: dir.appendingPathComponent("output.log"))) ?? Data()
        let hangs = try? String(contentsOf: dir.appendingPathComponent("hangs.txt"), encoding: .utf8)
        let memory = try? String(contentsOf: dir.appendingPathComponent("memory.txt"), encoding: .utf8)
        return Result(status: process.terminationStatus, reason: process.terminationReason, crash: crash, log: log,
                      hangs: hangs, memory: memory)
    }

    func testSegvStillDiesBySignalAndRecordsSignalAddressAndFrames() throws {
        let result = try runProbe("segv")
        XCTAssertEqual(result.reason, .uncaughtSignal)
        XCTAssertEqual(result.status, SIGSEGV)
        XCTAssertTrue(result.crash.contains("kind signal"))
        XCTAssertTrue(result.crash.contains("signal \(SIGSEGV) SIGSEGV"))
        XCTAssertTrue(result.crash.contains("addr 0x0"))
        XCTAssertTrue(result.crash.contains("end\n"))
        let frames = result.crash.components(separatedBy: "frames\n").last?
            .split(separator: "\n").filter { $0 != "end" } ?? []
        XCTAssertGreaterThanOrEqual(frames.count, 3)
    }

    private func frames(_ crash: String) -> [String] {
        crash.components(separatedBy: "frames\n").last?.split(separator: "\n").filter { $0 != "end" }.map(String.init) ?? []
    }

    func testTheFaultingFunctionIsTheFirstFrame() throws {
        let result = try runProbe("leaf")
        XCTAssertEqual(result.status, SIGSEGV)
        XCTAssertTrue(frames(result.crash).first?.contains("osw_probe_leaf_fault") == true,
                      "first frame was \(frames(result.crash).first ?? "none"); all: \(frames(result.crash))")
    }

    func testTheHandlerAndSigtrampAreNotInTheFrames() throws {
        let text = frames(try runProbe("segv").crash).joined(separator: "\n")
        XCTAssertFalse(text.contains("fatal_handler"))
        XCTAssertFalse(text.contains("_sigtramp"))
    }

    func testTheCallerOfTheFaultingFunctionFollowsIt() throws {
        let list = frames(try runProbe("leaf").crash)
        XCTAssertGreaterThanOrEqual(list.count, 2)
        XCTAssertTrue(list.dropFirst().first?.contains("main") == true, "second frame was \(list.dropFirst().first ?? "none")")
    }

    func testExceptionNameAndReasonEscapeBackslashesAndNewlines() throws {
        let result = try runProbe("exception-escapes")
        XCTAssertTrue(result.crash.contains("name My\\\\nError\\nName\n"), result.crash)
        XCTAssertTrue(result.crash.contains("reason C:\\\\new\\\\folder\\nsecond\n"), result.crash)
    }

    func testTrapIsRecordedAsSigtrap() throws {
        let result = try runProbe("trap")
        XCTAssertEqual(result.status, SIGTRAP)
        XCTAssertTrue(result.crash.contains("SIGTRAP"))
    }

    func testExceptionRecordIsFollowedByAbortRecord() throws {
        let result = try runProbe("exception")
        XCTAssertEqual(result.status, SIGABRT)
        let exception = result.crash.range(of: "kind exception")
        let abort = result.crash.range(of: "SIGABRT")
        XCTAssertNotNil(exception)
        XCTAssertNotNil(abort)
        XCTAssertLessThan(exception!.lowerBound, abort!.lowerBound)
        XCTAssertTrue(result.crash.contains("reason -[Foo bar]: unrecognized selector\\nsent to instance"))
    }

    func testOutputPrintedBeforeTheCrashIsCaptured() throws {
        let result = try runProbe("print-then-segv")
        let text = String(decoding: result.log, as: UTF8.self)
        XCTAssertTrue(text.contains("booting"))
        XCTAssertTrue(text.contains("Fatal error: Unexpectedly found nil"))
    }

    func testLogStopsAtOneMegabyteWithAMarker() throws {
        let result = try runProbe("flood")
        let marker = "[output truncated at 1 MB]"
        let text = String(decoding: result.log, as: UTF8.self)
        XCTAssertTrue(text.hasSuffix("\(marker)\n"))
        XCTAssertEqual(text.components(separatedBy: marker).count, 2, "marker written once")
        XCTAssertLessThanOrEqual(result.log.count, 1024 * 1024 + marker.count + 4)
        XCTAssertGreaterThanOrEqual(result.log.count, 1024 * 1024)
    }

    // MARK: P-11 watchdog

    func testABlockedMainQueueIsRecordedAsOneHangWithTheBlockingFrame() throws {
        let result = try runProbe("hang")
        XCTAssertEqual(result.status, 0)
        let hangs = try XCTUnwrap(result.hangs, "no hangs.txt")
        let headers = hangs.split(separator: "\n").filter { $0.hasPrefix("hang ") }
        XCTAssertEqual(headers.count, 1, hangs)
        let ms = Int(headers.first?.split(separator: " ")[1] ?? "") ?? 0
        XCTAssertGreaterThanOrEqual(ms, 2000, hangs)
        XCTAssertFalse(hangs.contains("ongoing"), "the hang ended before the probe stopped: \(hangs)")
        XCTAssertTrue(hangs.contains("osw_probe_block_main"), hangs)
    }

    func testAShortBlockRecordsNothing() throws {
        let result = try runProbe("short-hang")
        XCTAssertEqual(result.status, 0)
        XCTAssertNil(result.hangs, result.hangs ?? "")
    }

    func testTouchingMemoryRaisesThePeakOverTheBaseline() throws {
        let result = try runProbe("memory")
        XCTAssertEqual(result.status, 0)
        let memory = try XCTUnwrap(result.memory, "no memory.txt")
        let values = Dictionary(uniqueKeysWithValues: memory.split(separator: "\n").compactMap { line -> (String, Int)? in
            let parts = line.split(separator: " ")
            guard parts.count == 2, let value = Int(parts[1]) else { return nil }
            return (String(parts[0]), value)
        })
        let baseline = try XCTUnwrap(values["baseline"]), peak = try XCTUnwrap(values["peak"])
        XCTAssertGreaterThanOrEqual(peak - baseline, 60 * 1024 * 1024, memory)
    }
}
