import Testing
import Foundation
@testable import EditRunKit

/// Device run 1 rejected SideStore's real export. Its p12 has no MAC and no encryption (see the fixture), which
/// Security's SecPKCS12Import can't decode but LiveContainer's ZSign/OpenSSL reader opens. The validator must
/// accept whatever that reader accepts, because the same reader signs later.
@Suite struct SigningCertificateValidatorTests {
    final class MemoryStore: CertificateStore {
        var current: ImportedCertificate?
        func save(_ certificate: ImportedCertificate) throws { current = certificate }
    }

    /// Stands in for LiveContainer's `getCertTeamIdWithKeyData`: reads the fixture's team ID only when handed
    /// the fixture's exact bytes and password.
    static func signerReader(_ certificate: ImportedCertificate) -> SignerRead {
        certificate.p12 == SideStoreCertificateFixture.p12 && certificate.password == SideStoreCertificateFixture.password
            ? .teamId(SideStoreCertificateFixture.teamId) : .unreadable
    }

    @MainActor @Test func sideStoreExportIsImported() async {
        let store = MemoryStore()
        let validator = SigningCertificateValidator(read: Self.signerReader)
        let coordinator = CertificateImportCoordinator(gate: CertificateImportGate(store: store),
                                                       validate: { validator.validate($0) })
        coordinator.arm()

        #expect(await coordinator.handle(SideStoreCertificateFixture.callbackURL()) == .imported(teamId: SideStoreCertificateFixture.teamId))
        #expect(store.current == ImportedCertificate(p12: SideStoreCertificateFixture.p12,
                                                     password: SideStoreCertificateFixture.password))
    }

    func validate(_ read: SignerRead) -> Result<String, CertificateImportRejection> {
        SigningCertificateValidator { _ in read }
            .validate(ImportedCertificate(p12: SideStoreCertificateFixture.p12, password: "any"))
    }

    @Test func unreadableP12IsRejectedAtOpenP12() {
        #expect(validate(.unreadable) == .failure(.openP12))
    }

    @Test func aKnownWrongPasswordSaysSo() {
        #expect(validate(.wrongPassword) == .failure(.wrongPassword))
    }

    @Test func signerThatCouldNotLoadIsNotBlamedOnTheFile() {
        #expect(validate(.signerUnavailable) == .failure(.signerUnavailable))
    }

    @Test func certificateWithoutTeamIdIsRejectedAtTeamId() {
        #expect(validate(.teamId("")) == .failure(.teamId))
    }

    @Test func eachRejectionExplainsItselfDifferently() throws {
        let messages = try [CertificateImportRejection.openP12, .wrongPassword, .signerUnavailable, .teamId]
            .map { try #require($0.errorDescription) }
        #expect(Set(messages).count == messages.count)
        #expect(!CertificateImportRejection.signerUnavailable.stage.isEmpty)
    }
}
