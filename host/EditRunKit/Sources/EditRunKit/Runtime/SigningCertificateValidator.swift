import Foundation

/// What the signer's reader (ZSign/OpenSSL) made of a p12, told apart so each failure gets its own message.
public enum SignerRead: Equatable, Sendable {
    /// Opened: the certificate's team ID, "" if it has none (no OU).
    case teamId(String)
    /// The signer opened nothing and Security confirmed the password is wrong (errSecAuthFailed).
    case wrongPassword
    /// The signer couldn't open it: wrong password or damaged file (Security can't always say which).
    case unreadable
    /// The signing framework (ZSign) isn't loaded, so nothing could be read.
    case signerUnavailable
}

/// Decides whether an imported certificate can sign, using only the reader the runtime later signs with.
///
/// No SecPKCS12Import pre-check: SideStore exports a p12 with no MAC and no encryption (CodeSignKit
/// `PKCS12Builder`), which Security rejects with errSecDecode while LiveContainer's ZSign/OpenSSL reader opens it.
/// Security is consulted only after the signer has already failed, and only errSecAuthFailed is trusted.
public struct SigningCertificateValidator: Sendable {
    private let read: @Sendable (ImportedCertificate) -> SignerRead

    /// `read` wraps LiveContainer's `getCertTeamIdWithKeyData`, whose bare nil hides why it failed.
    public init(read: @escaping @Sendable (ImportedCertificate) -> SignerRead) {
        self.read = read
    }

    public func validate(_ certificate: ImportedCertificate) -> Result<String, CertificateImportRejection> {
        switch read(certificate) {
        case .signerUnavailable: .failure(.signerUnavailable)
        case .wrongPassword: .failure(.wrongPassword)
        case .unreadable: .failure(.openP12)
        case .teamId(let id) where id.isEmpty: .failure(.teamId)
        case .teamId(let id): .success(id)
        }
    }
}
