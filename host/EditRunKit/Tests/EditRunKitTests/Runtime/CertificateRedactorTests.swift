import Testing
import Foundation
@testable import EditRunKit

@Suite struct CertificateRedactorTests {
    static let cert = ImportedCertificate(p12: Data((0..<600).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }),
                                          password: "hunter2-Pa55word")

    @Test func scrubsThePasswordAndBothBase64Forms() {
        let base64 = Self.cert.p12.base64EncodedString()
        let percent = base64.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let text = "pw \(Self.cert.password); b64 \(base64); url \(percent)"
        let scrubbed = CertificateRedactor(certificate: Self.cert).redact(text)
        #expect(!scrubbed.contains(Self.cert.password))
        #expect(!scrubbed.contains(String(base64.prefix(24))))
        #expect(!scrubbed.contains(String(percent.prefix(24))))
    }

    @Test func leavesTextAloneWithoutACertificate() {
        #expect(CertificateRedactor(certificate: nil).redact("zsign: failed") == "zsign: failed")
    }
}
