import Testing
import Foundation
@testable import EditRunKit

@Suite struct CertificateImportGateTests {
    final class TestClock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_000_000)
        func advance(_ seconds: TimeInterval) { now += seconds }
    }

    final class MemoryStore: CertificateStore {
        var current: ImportedCertificate?
        init(_ current: ImportedCertificate?) { self.current = current }
        func save(_ certificate: ImportedCertificate) throws { current = certificate }
    }

    static let goodPassword = "s3cret-pw"
    static let teamId = "TEAM123456"
    let oldIdentity = ImportedCertificate(p12: Data("old-p12".utf8), password: "old")
    let clock = TestClock()
    let store: MemoryStore

    init() { store = MemoryStore(oldIdentity) }

    func gate() -> CertificateImportGate {
        CertificateImportGate(store: store, now: { [clock] in clock.now })
    }

    /// What the coordinator does: claim the callback, validate the certificate, then complete the import.
    func handle(_ gate: inout CertificateImportGate, _ url: URL) -> CertificateImportOutcome {
        switch gate.claim(url) {
        case .ignored(let reason): return .ignored(reason)
        case .rejected(let rejection): return .rejected(rejection)
        case .validate(let cert):
            let validation: Result<String, CertificateImportRejection> =
                cert.password == Self.goodPassword ? .success(Self.teamId) : .failure(.openP12)
            return gate.complete(cert, validation)
        }
    }

    func callback(p12: String = "new-p12", password: String = goodPassword) throws -> URL {
        let cert = Data(p12.utf8).base64EncodedString()
            .addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        return try #require(URL(string: "appwright://certificate?cert=\(cert)&password=\(password)"))
    }

    @Test func unsolicitedCallbackIsIgnored() throws {
        var gate = gate()
        #expect(handle(&gate, try callback()) == .ignored(.notPending))
        #expect(store.current == oldIdentity)
    }

    @Test func expiredPendingImportIsIgnored() throws {
        var gate = gate()
        gate.arm()
        clock.advance(CertificateImportGate.defaultWindow + 1)
        #expect(handle(&gate, try callback()) == .ignored(.expired))
        #expect(store.current == oldIdentity)
    }

    @Test func pendingImportIsSingleUse() throws {
        var gate = gate()
        gate.arm()
        clock.advance(CertificateImportGate.defaultWindow - 1)
        #expect(handle(&gate, try callback()) == .imported(teamId: Self.teamId))
        let imported = store.current

        #expect(handle(&gate, try callback(p12: "attacker-p12")) == .ignored(.notPending))
        #expect(store.current == imported)
    }

    @Test func aRejectedCallbackAlsoUsesUpThePendingImport() throws {
        var gate = gate()
        gate.arm()
        #expect(handle(&gate, try callback(password: "wrong")) == .rejected(.openP12))
        #expect(handle(&gate, try callback()) == .ignored(.notPending))
        #expect(store.current == oldIdentity)
    }

    @Test func invalidP12KeepsTheOldIdentity() throws {
        var gate = gate()
        gate.arm()
        #expect(handle(&gate, try callback(password: "wrong")) == .rejected(.openP12))
        #expect(store.current == oldIdentity)
    }

    @Test func malformedCallbackKeepsTheOldIdentity() throws {
        var gate = gate()
        gate.arm()
        let url = try #require(URL(string: "appwright://certificate?password=x"))
        #expect(handle(&gate, url) == .rejected(.decode(.missingCertificate)))
        #expect(store.current == oldIdentity)
    }

    @Test func validP12ReplacesTheIdentity() throws {
        var gate = gate()
        gate.arm()
        #expect(handle(&gate, try callback()) == .imported(teamId: Self.teamId))
        #expect(store.current == ImportedCertificate(p12: Data("new-p12".utf8), password: Self.goodPassword))
    }

    @Test func claimConsumesThePendingImportBeforeValidationStarts() throws {
        var gate = gate()
        gate.arm()
        guard case .validate = gate.claim(try callback()) else { Issue.record("expected validate"); return }
        #expect(!gate.isPending)
        #expect(gate.claim(try callback(p12: "attacker-p12")) == .ignored(.notPending))
    }

    @Test func aFailedValidationStoresNothing() throws {
        var gate = gate()
        gate.arm()
        guard case .validate(let cert) = gate.claim(try callback()) else { Issue.record("expected validate"); return }
        #expect(gate.complete(cert, .failure(.teamId)) == .rejected(.teamId))
        #expect(store.current == oldIdentity)
    }

    @Test func rejectionMessagesCarryNoCertificateMaterial() throws {
        let rejections: [CertificateImportRejection] = [
            .openP12, .wrongPassword, .signerUnavailable, .teamId, .decode(.invalidBase64), .saveFailed, .notP12, .fileTooLarge,
        ]
        for rejection in rejections {
            let message = try #require(rejection.errorDescription)
            #expect(!message.contains(Self.goodPassword))
            #expect(!message.localizedCaseInsensitiveContains("stage"), "stage names are for logs, not people")
            #expect(message.hasSuffix("Your current certificate is unchanged."))
        }
    }
}
