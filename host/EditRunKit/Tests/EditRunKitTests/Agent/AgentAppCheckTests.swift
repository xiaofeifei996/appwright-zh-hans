import Testing
import Foundation
@testable import EditRunKit

@Suite struct AgentAppCheckTests {
    private func record(_ outcome: GuestLaunchRecord.Outcome) -> GuestLaunchRecord {
        GuestLaunchRecord(runtime: .stub, build: 1, outcome: outcome, redactor: CertificateRedactor(certificate: nil))
    }

    @Test(arguments: [GuestLaunchRecord.Outcome.certificateMissing, .extensionMissing, .signatureRejected])
    func aMissingCertificateOrRuntimeIsUnavailable(outcome: GuestLaunchRecord.Outcome) {
        #expect(AgentAppCheck.classify(launch: record(outcome), end: .exited, stopRequestedByCheck: false) == .unavailable)
    }

    @Test func aSceneTimeoutOrSigningFailureIsALaunchFailure() {
        #expect(AgentAppCheck.classify(launch: record(.launchFailed), end: .exited, stopRequestedByCheck: false) == .launchFailed)
        #expect(AgentAppCheck.classify(launch: record(.signFailed), end: .exited, stopRequestedByCheck: false) == .launchFailed)
    }

    @Test func anExitThatTheHostReadAsACrashIsACrash() {
        #expect(AgentAppCheck.classify(launch: record(.crashed), end: .exited, stopRequestedByCheck: false) == .crashed)
    }

    @Test func theUserStoppingOrHidingTheAppIsStoppedByUser() {
        #expect(AgentAppCheck.classify(launch: record(.stopped), end: .exited, stopRequestedByCheck: false) == .stoppedByUser)
        #expect(AgentAppCheck.classify(launch: record(.launched), end: .hidden, stopRequestedByCheck: false) == .stoppedByUser)
        #expect(AgentAppCheck.classify(launch: record(.stopped), end: .hidden, stopRequestedByCheck: false) == .stoppedByUser)
        #expect(AgentAppCheck.classify(launch: record(.replaced), end: .exited, stopRequestedByCheck: false) == .stoppedByUser)
    }

    @Test func theChecksOwnStopAfterTheWindowIsHealthy() {
        #expect(AgentAppCheck.classify(launch: record(.stopped), end: .windowElapsed, stopRequestedByCheck: true) == .running)
        #expect(AgentAppCheck.classify(launch: record(.launched), end: .windowElapsed, stopRequestedByCheck: false) == .running)
    }

    @Test func aUserStopDuringTheWindowIsNotMistakenForTheChecksOwn() {
        #expect(AgentAppCheck.classify(launch: record(.stopped), end: .exited, stopRequestedByCheck: true) == .stoppedByUser)
    }

    @Test func onlyAHealthyFinalCheckWithLaunchingOnStaysOpen() {
        #expect(AgentAppCheck.shouldLeaveOpen(isFinal: true, outcome: .running, launchesAfterBuild: true))
        #expect(!AgentAppCheck.shouldLeaveOpen(isFinal: true, outcome: .running, launchesAfterBuild: false))
        #expect(!AgentAppCheck.shouldLeaveOpen(isFinal: false, outcome: .running, launchesAfterBuild: true))
        #expect(!AgentAppCheck.shouldLeaveOpen(isFinal: true, outcome: .crashed, launchesAfterBuild: true))
    }

    @Test func writtenRecordsRoundTripThroughTheParser() throws {
        let signal = GuestCrashRecordWriter.signalRecord(signal: 5, name: "SIGTRAP", address: "0x1f", frames: ["0 App 0x1 f", "1 App 0x2 g"])
        let report = try #require(GuestCrashParser.parse(crash: Data(signal.utf8), log: Data("Fatal error: nil\n".utf8)))
        #expect(report.kind == .signal && report.signal == 5 && report.name == "SIGTRAP")
        #expect(report.faultAddress == "0x1f")
        #expect(report.frames == ["0 App 0x1 f", "1 App 0x2 g"])
        let exception = GuestCrashRecordWriter.exceptionRecord(name: "NSRangeException", reason: "a\nb", frames: ["0 x"])
        let parsed = try #require(GuestCrashParser.parse(crash: Data(exception.utf8), log: nil))
        #expect(parsed.kind == .exception && parsed.reason == "a\nb" && parsed.name == "NSRangeException")
    }
}
