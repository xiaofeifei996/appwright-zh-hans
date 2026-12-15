import Foundation

/// Scrubs a signing certificate's password and base64 (raw and percent-encoded, as a store's callback
/// carries it) from free-form text. Every string that reaches a run record or log goes through one.
public struct CertificateRedactor: Equatable, Sendable {
    /// Longest first, so a password that is a substring of the base64 can't leave a partial match.
    private let secrets: [String]

    public init(certificate: ImportedCertificate?) {
        self.secrets = certificate.map(Self.secrets(of:)) ?? []
    }

    public func redact(_ text: String) -> String {
        secrets.reduce(text) { $0.replacingOccurrences(of: $1, with: "<redacted>") }
    }

    private static func secrets(of certificate: ImportedCertificate) -> [String] {
        let base64 = certificate.p12.base64EncodedString()
        let encoded = base64.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? base64
        return [base64, encoded, certificate.password]
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
    }
}

extension CertificateRedactor: CustomStringConvertible, CustomDebugStringConvertible {
    /// Never prints the secrets it holds.
    public var description: String { "CertificateRedactor(\(secrets.count) secrets)" }
    public var debugDescription: String { description }
}
