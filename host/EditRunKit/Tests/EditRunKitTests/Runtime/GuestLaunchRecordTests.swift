import Testing
import Foundation
@testable import EditRunKit

@Suite struct GuestLaunchRecordTests {
    let cert = CertificateRedactorTests.cert
    var redactor: CertificateRedactor { CertificateRedactor(certificate: cert) }

    func record(detail: String? = nil) -> GuestLaunchRecord {
        var record = GuestLaunchRecord(runtime: .embedded, build: 3, outcome: .launched, redactor: redactor)
        record.installMs = 30; record.signMs = 900; record.verifyMs = 4; record.signatureValid = true
        record.launchToFirstSceneMs = 650; record.editToRunMs = 5_700; record.ranForMs = 12_000
        record.setDetail(detail, redactor: redactor)
        return record
    }

    @Test func encodedRecordNeverContainsTheCertificate() throws {
        // Errors are kept verbatim, so a signer that echoes its inputs must not leak them.
        let b64 = cert.p12.base64EncodedString()
        let record = record(detail: "zsign: bad password \(cert.password); p12=\(b64)")
        let json = try #require(String(data: try record.jsonData(), encoding: .utf8))
        #expect(!json.contains(cert.password))
        let window = 12
        let slices = stride(from: 0, to: b64.count - window, by: 1).map { String(b64.dropFirst($0).prefix(window)) }
        #expect(slices.allSatisfy { !json.contains($0) })
        #expect(json.contains("zsign: bad password"))
    }

    @Test func aFailureOutcomeBuiltFromAnErrorIsScrubbedToo() throws {
        let record = GuestLaunchRecord(runtime: .embedded, build: 1, outcome: .signFailed,
                                       detail: "openssl: \(cert.password)", redactor: redactor)
        let json = try #require(String(data: try record.jsonData(), encoding: .utf8))
        #expect(!json.contains(cert.password))
    }

    @Test func roundTrips() throws {
        let original = record(detail: "ok")
        let decoded = try GuestLaunchRecord.decode(try original.jsonData())
        #expect(decoded == original)
        #expect(decoded.outcome == .launched)
        #expect(decoded.runtime == .embedded)
    }

    @Test func recordsWrittenBeforeTheHomeScreenDecodeAsBuildLaunches() throws {
        var object = try #require(JSONSerialization.jsonObject(with: try record().jsonData()) as? [String: Any])
        object["source"] = nil
        object["tapToFirstSceneMs"] = nil
        let decoded = try GuestLaunchRecord.decode(try JSONSerialization.data(withJSONObject: object))
        #expect(decoded.source == .build)
        #expect(decoded.tapToFirstSceneMs == nil)
        #expect(decoded.build == 3)
    }

    @Test func aHomeLaunchEncodesItsSourceAndTapTiming() throws {
        var home = GuestLaunchRecord(runtime: .embedded, build: 4, outcome: .launched, source: .home, redactor: redactor)
        home.tapToFirstSceneMs = 820
        let object = try #require(JSONSerialization.jsonObject(with: try home.jsonData()) as? [String: Any])
        #expect(object["source"] as? String == "home")
        #expect(object["tapToFirstSceneMs"] as? Double == 820)
        #expect(try GuestLaunchRecord.decode(try home.jsonData()) == home)
    }

    @Test func buildLaunchesDefaultToTheBuildSource() {
        #expect(record().source == .build)
    }

    @Test func sessionExitsMapToOutcomesAndDetails() {
        #expect(GuestLaunchRecord.Outcome(.stopped) == .stopped)
        #expect(GuestLaunchRecord.Outcome(.replaced) == .replaced)
        #expect(GuestLaunchRecord.Outcome(.crashed(lastError: "x")) == .crashed)
        #expect(GuestLaunchRecord.Outcome(.launchFailed("y")) == .launchFailed)
        #expect(GuestSession.ExitReason.crashed(lastError: "x").detail == "x")
        #expect(GuestSession.ExitReason.launchFailed("y").detail == "y")
        #expect(GuestSession.ExitReason.stopped.detail == nil)
    }

    @Test func preflightFailuresMapToOutcomes() {
        #expect(GuestLaunchRecord.Outcome(LaunchPreflight.Result.certificateMissing) == .certificateMissing)
        #expect(GuestLaunchRecord.Outcome(LaunchPreflight.Result.extensionMissing) == .extensionMissing)
        #expect(GuestLaunchRecord.Outcome(LaunchPreflight.Result.ok) == nil)
    }
}

@Suite struct SignErrorOutcomeTests {
    @Test func aRejectedCertificateOffersTheImportAction() {
        // LCAppInfo reports a rotated or revoked certificate through this key, not through the signer's message.
        let outcome = GuestLaunchRecord.Outcome(signError: "lc.signer.latestCertificateInvalidErr")
        #expect(outcome == .signatureRejected)
        #expect(LaunchStatus.blocked(outcome, detail: nil).needsCertificate)
    }

    @Test func aMissingCertificateOffersTheImportAction() {
        let outcome = GuestLaunchRecord.Outcome(signError: "lc.signer.noCertificateFoundErr")
        #expect(outcome == .certificateMissing)
        #expect(LaunchStatus.blocked(outcome, detail: nil).needsCertificate)
    }

    @Test func anyOtherSigningErrorStaysAGenericFailure() {
        #expect(GuestLaunchRecord.Outcome(signError: "zsign: bad password") == .signFailed)
        #expect(GuestLaunchRecord.Outcome(signError: "") == .signFailed)
    }
}

/// The verdict Build & Run and launch-from-home share after signing: a sign error wins, then an invalid signature.
@Suite struct SignVerdictTests {
    typealias Outcome = GuestLaunchRecord.Outcome

    @Test(arguments: [
        (nil as String?, true, nil as Outcome?),
        (nil, false, .signatureRejected),
        ("lc.signer.noCertificateFoundErr", true, .certificateMissing),
        ("lc.signer.latestCertificateInvalidErr", true, .signatureRejected),
        ("zsign: bad password", true, .signFailed),
        ("zsign: bad password", false, .signFailed),                              // the error wins over the check
        ("lc.signer.noCertificateFoundErr", false, .certificateMissing),
    ])
    func mapsSigningResultToAnOutcome(signError: String?, signatureValid: Bool, expected: Outcome?) {
        #expect(Outcome(signError: signError, signatureValid: signatureValid) == expected)
    }
}

@Suite struct GuestLaunchRecordCrashTests {
    @Test func aRecordWithoutACrashFieldDecodesWithNilCrash() throws {
        let json = #"{"runtime":"stub","build":1,"source":"build","outcome":"crashed"}"#
        #expect(try GuestLaunchRecord.decode(Data(json.utf8)).crash == nil)
    }

    @Test func theCrashSummaryRoundTrips() throws {
        var record = GuestLaunchRecord(runtime: .embedded, build: 2, outcome: .crashed, redactor: CertificateRedactor(certificate: nil))
        record.crash = GuestCrashSummary(kind: .signal, signal: 11, name: "SIGSEGV", faultAddress: "0x0", frames: ["0 a"])
        #expect(try GuestLaunchRecord.decode(record.jsonData()).crash == record.crash)
    }

    @Test func aCrashedLaunchStatusReadsItsReasonFromTheCrash() {
        var record = GuestLaunchRecord(runtime: .embedded, build: 2, outcome: .crashed, detail: "lastError",
                                       redactor: CertificateRedactor(certificate: nil))
        record.crash = GuestCrashSummary(kind: .signal, signal: 11, name: "SIGSEGV", faultAddress: "0x0")
        #expect(LaunchStatus(record) == .exited(.crashed, detail: "SIGSEGV at 0x0", ranForMs: nil))
    }
}
