import Foundation

/// A signing certificate imported from SideStore, AltStore or a .p12 file: the p12 bytes and their password.
/// Descriptions are redacted so a stray `print`/log can't leak either.
public struct ImportedCertificate: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let p12: Data
    public let password: String

    public init(p12: Data, password: String) {
        self.p12 = p12
        self.password = password
    }

    public var description: String { "ImportedCertificate(p12: \(p12.count) bytes, password: <redacted>)" }
    public var debugDescription: String { description }
}

/// Why a certificate callback URL was rejected. Cases carry no payload, so no secret can reach a message.
public enum CertificateCallbackError: Error, Equatable, Sendable, LocalizedError {
    case wrongScheme, wrongHost, missingCertificate, missingPassword, invalidBase64, emptyCertificate

    public var errorDescription: String? {
        switch self {
        case .wrongScheme: "The certificate link was not meant for Appwright."
        case .wrongHost: "The link is not a certificate import."
        case .missingCertificate: "The store did not send a certificate."
        case .missingPassword: "The store did not send the certificate password."
        case .invalidBase64: "The certificate the store sent is not valid base64."
        case .emptyCertificate: "The store sent an empty certificate."
        }
    }
}

/// SideStore's and AltStore's certificate export handshake: we open `<scheme>://certificate?callback_template=…`
/// and the store opens the template with `$(BASE64_CERT)` and `$(PASSWORD)` filled in.
/// Mirrors LiveContainer's `LCSettingsView.handleURL`, with explicit errors.
public enum CertificateCallback {
    public static let defaultScheme = "appwright"
    static let host = "certificate"

    public static func importURL(for store: SigningStore = .sideStore, callbackScheme: String = defaultScheme) -> URL {
        let template = "\(callbackScheme)://\(host)?cert=$(BASE64_CERT)&password=$(PASSWORD)"
        let encoded = template.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? template
        // Safe: the scheme/host are constants and the query is fully percent-encoded.
        return URL(string: "\(store.certificateScheme)://\(host)?callback_template=\(encoded)")!
    }

    public static func parse(_ url: URL, callbackScheme: String = defaultScheme) -> Result<ImportedCertificate, CertificateCallbackError> {
        guard url.scheme?.lowercased() == callbackScheme.lowercased() else { return .failure(.wrongScheme) }
        guard url.host?.lowercased() == host else { return .failure(.wrongHost) }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        guard let rawCert = query["cert"] ?? nil else { return .failure(.missingCertificate) }
        guard let password = query["password"] ?? nil else { return .failure(.missingPassword) }
        // URLComponents already decoded once; decode again like upstream in case SideStore double-encodes.
        let base64 = rawCert.removingPercentEncoding ?? rawCert
        guard !base64.isEmpty else { return .failure(.emptyCertificate) }
        guard let p12 = Data(base64Encoded: base64) else { return .failure(.invalidBase64) }
        guard !p12.isEmpty else { return .failure(.emptyCertificate) }
        return .success(ImportedCertificate(p12: p12, password: password))
    }
}
