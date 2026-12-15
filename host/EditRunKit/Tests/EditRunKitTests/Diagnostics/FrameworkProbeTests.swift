import Foundation
import Testing
@testable import EditRunKit

@Suite struct FrameworkProbeTests {
    private func line(_ json: String) -> String { FrameworkProbeLog.prefix + json }

    private let camera = #"{"step":"camera","statusBefore":"notDetermined","prompted":true,"authorization":"authorized","works":true,"detail":"1920x1080","elapsedMs":2140}"#

    @Test func untaggedLinesAreIgnored() {
        let log = ["hello from the app", line(camera), "OSWPROBEX {\"step\":\"speech\"}", ""].joined(separator: "\n")
        let parsed = FrameworkProbeLog.parse(log)
        #expect(parsed.steps.map(\.name) == [.camera])
        #expect(parsed.steps.first?.prompted == true)
    }

    @Test func aTruncatedLastLineIsDropped() {
        let log = [line(camera), line(#"{"step":"microphone","statusBefore":"notDeter"#)].joined(separator: "\n")
        #expect(FrameworkProbeLog.parse(log).steps.map(\.name) == [.camera])
    }

    @Test func malformedAndUnknownStepsAreSkippedWithoutStoppingTheParse() {
        let log = [line("{not json"), line(#"{"step":"teleport","statusBefore":"x","authorization":"x","detail":"","elapsedMs":1}"#),
                   line(camera)].joined(separator: "\n")
        #expect(FrameworkProbeLog.parse(log).steps.map(\.name) == [.camera])
    }

    @Test func withoutADoneLineTheRunIsUnfinished() {
        #expect(FrameworkProbeLog.parse(line(camera)).finished == false)
        #expect(FrameworkProbeLog.parse(line(camera) + "\n" + line(#"{"done":true}"#)).finished == true)
    }

    @Test func aRepeatedStepKeepsTheLastEntryInItsOriginalPosition() {
        let retry = #"{"step":"camera","statusBefore":"authorized","authorization":"authorized","works":false,"detail":"no frame","elapsedMs":9}"#
        let mic = #"{"step":"microphone","statusBefore":"authorized","authorization":"authorized","works":true,"detail":"","elapsedMs":3}"#
        let steps = FrameworkProbeLog.parse([line(camera), line(mic), line(retry)].joined(separator: "\n")).steps
        #expect(steps.map(\.name) == [.camera, .microphone])
        #expect(steps.first?.works == false)
        #expect(steps.first?.prompted == nil)
    }

    @Test func aLineSeparatorInsideAStepIsNotALineBreak() {
        // JSONSerialization leaves U+2028 / U+2029 / U+0085 unescaped; only "\n" ends a record.
        let detail = "heard: fox\u{2028}jumps\u{2029}over\u{85}dog"
        let json = #"{"step":"speech","statusBefore":"authorized","authorization":"authorized","works":true,"detail":"\#(detail)","elapsedMs":4}"#
        let parsed = FrameworkProbeLog.parse(line(json) + "\r\n" + line(#"{"done":true}"#) + "\n")
        #expect(parsed.steps.first?.detail == detail)
        #expect(parsed.finished)
    }

    private func step(authorization: String, prompted: Bool?, works: Bool?) -> FrameworkProbeStep {
        FrameworkProbeStep(name: .camera, statusBefore: "notDetermined", prompted: prompted, authorization: authorization,
                           works: works, detail: "", elapsedMs: 1)
    }

    @Test func aWorkingCaptureIsWorks() {
        #expect(step(authorization: "authorized", prompted: true, works: true).verdict == .works)
        #expect(step(authorization: "limited", prompted: nil, works: true).verdict == .works)
    }

    @Test func denialAfterAPromptIsDistinctFromAnExtensionThatNeverPrompts() {
        #expect(step(authorization: "denied", prompted: true, works: false).verdict == .deniedAfterPrompt)
        #expect(step(authorization: "denied", prompted: false, works: false).verdict == .deniedNoPrompt)
        #expect(step(authorization: "notDetermined", prompted: false, works: false).verdict == .deniedNoPrompt)
        #expect(step(authorization: "restricted", prompted: nil, works: false).verdict == .deniedNoPrompt)
    }

    @Test func grantedButNothingCapturedIsPromptedNoCapture() {
        #expect(step(authorization: "authorizedWhenInUse", prompted: true, works: false).verdict == .promptedNoCapture)
        #expect(step(authorization: "authorized", prompted: nil, works: nil).verdict == .promptedNoCapture)
    }

    @Test func aStepThatNeverReportedIsNotRun() {
        let record = FrameworkProbeRecord(startedAt: Date(timeIntervalSince1970: 0), osVersion: "27.2", deviceModel: "iPhone",
                                          buildSeconds: 1, coldModuleCache: true, buildFailed: false,
                                          steps: FrameworkProbeLog.parse(line(camera)).steps, finished: false)
        #expect(record.verdict(of: .camera) == .works)
        #expect(record.verdict(of: .speech) == .notRun)
    }

    @Test func theRecordRoundTripsThroughJSON() throws {
        let record = FrameworkProbeRecord(startedAt: Date(timeIntervalSince1970: 1_700_000_000), osVersion: "27.2",
                                          deviceModel: "iPhone17,1", buildSeconds: 12.5, coldModuleCache: true, buildFailed: false,
                                          steps: FrameworkProbeLog.parse(line(camera)).steps, finished: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(FrameworkProbeRecord.self, from: encoder.encode(record))
        #expect(decoded == record)
        #expect(record.schema == 1)
    }
}

@Suite struct FrameworkProbeCollectorTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fwprobe-\(UUID().uuidString)")
    private let header = FrameworkProbeCollector.Header(
        startedAt: Date(timeIntervalSince1970: 1_700_000_000), osVersion: "27.2", deviceModel: "iPhone17,1",
        buildSeconds: 9.5, coldModuleCache: true, buildFailed: false)

    private func decodeRecord() throws -> FrameworkProbeRecord {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(FrameworkProbeRecord.self,
                                  from: Data(contentsOf: folder.appendingPathComponent(FrameworkProbeCollector.recordFileName)))
    }

    @Test func collectingWritesTheRawTaggedLinesAndTheParsedRecordIntoTheRunFolder() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let tagged = FrameworkProbeLog.prefix + #"{"step":"camera","statusBefore":"notDetermined","prompted":true,"authorization":"authorized","works":true,"detail":"x","elapsedMs":5}"#
        let log = "noise\n\(tagged)\n\(FrameworkProbeLog.prefix){\"done\":true}\nmore noise\n"
        let record = try FrameworkProbeCollector.collect(log: Data(log.utf8), header: header, into: folder)
        #expect(record.steps.map(\.name) == [.camera] && record.finished)
        let raw = try String(contentsOf: folder.appendingPathComponent(FrameworkProbeCollector.rawLinesFileName), encoding: .utf8)
        #expect(raw.split(separator: "\n").allSatisfy { $0.hasPrefix(FrameworkProbeLog.prefix) } && raw.contains("\"camera\""))
        #expect(try decodeRecord() == record)
        #expect(record.buildSeconds == 9.5 && record.coldModuleCache)
    }

    @Test func aBuildFailureStillWritesARecordMarkedBuildFailed() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var failed = header
        failed.buildFailed = true
        let record = try FrameworkProbeCollector.collect(log: nil, header: failed, into: folder)
        #expect(record.buildFailed && record.steps.isEmpty && !record.finished)
        #expect(try decodeRecord().buildFailed)
        #expect(record.verdict(of: .camera) == .notRun)
    }

    @Test func theRunFolderNameIsAColonFreeTimestampAndTheProbeSuffix() {
        #expect(FrameworkProbeCollector.runFolderName(at: Date(timeIntervalSince1970: 1_700_000_000)) == "20231114T221320Z-fwprobe")
    }
}
