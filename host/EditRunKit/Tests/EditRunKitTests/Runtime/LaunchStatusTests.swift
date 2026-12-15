import Testing
@testable import EditRunKit

@Suite struct LaunchStatusTests {
    func status(_ outcome: GuestLaunchRecord.Outcome, detail: String? = nil, ranForMs: Double? = nil) -> LaunchStatus {
        var record = GuestLaunchRecord(runtime: .stub, build: 1, outcome: outcome, detail: detail,
                                       redactor: CertificateRedactor(certificate: nil))
        record.ranForMs = ranForMs
        return LaunchStatus(record)
    }

    @Test func aLaunchedGuestIsRunning() {
        #expect(status(.launched) == .running)
    }

    @Test(arguments: [GuestLaunchRecord.Outcome.stopped, .crashed, .replaced])
    func anEndedGuestIsExited(outcome: GuestLaunchRecord.Outcome) {
        #expect(status(outcome, detail: "x", ranForMs: 4200) == .exited(outcome, detail: "x", ranForMs: 4200))
    }

    @Test(arguments: [(0.0, "less than a second"), (400, "less than a second"), (1000, "1 s"), (42_900, "42 s"),
                      (60_000, "1 min"), (125_000, "2 min 5 s"), (3_600_000, "60 min")])
    func howLongTheAppRanReadsAsAShortDuration(ms: Double, text: String) {
        #expect(LaunchStatus.ranForDescription(ms: ms) == text)
    }

    @Test(arguments: [GuestLaunchRecord.Outcome.launchFailed, .signFailed, .signatureRejected,
                      .certificateMissing, .extensionMissing])
    func aLaunchThatNeverStartedIsBlocked(outcome: GuestLaunchRecord.Outcome) {
        #expect(status(outcome, detail: "why") == .blocked(outcome, detail: "why"))
    }

    @Test func onlyCertificateProblemsOfferTheSideStoreImport() {
        #expect(LaunchStatus.blocked(.certificateMissing, detail: nil).needsCertificate)
        #expect(LaunchStatus.blocked(.signatureRejected, detail: nil).needsCertificate)
        #expect(!LaunchStatus.blocked(.signFailed, detail: nil).needsCertificate)
        #expect(!LaunchStatus.running.needsCertificate)
    }

    private func record(_ outcome: GuestLaunchRecord.Outcome, detail: String?, crash: GuestCrashSummary?) -> LaunchStatus {
        var record = GuestLaunchRecord(runtime: .embedded, build: 1, outcome: outcome, detail: detail,
                                       redactor: CertificateRedactor(certificate: nil))
        record.crash = crash
        return LaunchStatus(record)
    }

    @Test func aCrashBeforeTheFirstSceneShowsItsReasonNotTheGenericExitText() {
        let crash = GuestCrashSummary(kind: .signal, signal: 5, name: "SIGTRAP", reason: "Fatal error: nil")
        #expect(record(.launchFailed, detail: "The app exited before it started.", crash: crash)
                == .blocked(.launchFailed, detail: "Fatal error: nil (SIGTRAP)"))
    }

    @Test func aBlockedLaunchKeepsItsDetailWhenTheCrashHasNoReason() {
        let empty = GuestCrashSummary(kind: .unknown)
        #expect(record(.launchFailed, detail: "why", crash: empty) == .blocked(.launchFailed, detail: "why"))
    }

    @Test func anEmptyCrashReasonFallsBackToTheRecordDetailNotABlankOne() {
        let empty = GuestCrashSummary(kind: .unknown)
        #expect(record(.crashed, detail: nil, crash: empty) == .exited(.crashed, detail: nil, ranForMs: nil))
        #expect(record(.crashed, detail: "lastError", crash: empty) == .exited(.crashed, detail: "lastError", ranForMs: nil))
    }
}
