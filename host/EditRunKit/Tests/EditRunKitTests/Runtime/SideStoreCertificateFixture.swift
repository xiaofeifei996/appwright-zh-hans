import Foundation

/// A p12 laid out exactly like SideStore's export (CodeSignKit `PKCS12Builder` d0c6771, used by
/// SideStore `CertificateManager.convert`): a plain PKCS#8 keyBag and a certBag, **no MAC and no encryption**.
/// The password SideStore sends with it (the certificate serial) protects nothing. Throwaway self-signed
/// test identity (CN "iPhone Developer: Test (ABCDE12345)", OU = team ID), generated for this test only.
enum SideStoreCertificateFixture {
    static let teamId = "52M9C6892K"
    /// SideStore's export password: the certificate serial number.
    static let password = "2C73A6A39602FDEACB678D3121212F20BB6ACDCB"
    static let base64 = """
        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
        2EKLii4zL1SVzJy/JU8bP4Luaw==
        """.replacingOccurrences(of: "\n", with: "")
    static var p12: Data { Data(base64Encoded: base64)! }

    /// The callback SideStore opens: `ExportCertificateDialog` fills the template with
    /// `activeSigningCertificateBase64Encoded` (base64 percent-encoded with `+`, `/`, `=` escaped) and the raw password.
    static func callbackURL(scheme: String = "appwright") -> URL {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: ";/?:@&=+$, ")
        let cert = base64.addingPercentEncoding(withAllowedCharacters: allowed)!
        return URL(string: "\(scheme)://certificate?cert=\(cert)&password=\(password)")!
    }
}
