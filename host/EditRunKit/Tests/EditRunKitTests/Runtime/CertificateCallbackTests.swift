import Testing
import Foundation
@testable import EditRunKit

@Suite struct CertificateCallbackTests {
    // Base64 with both '+' and '/' (bytes chosen so the encoding contains them).
    let p12 = Data([0xfb, 0xff, 0xbf, 0x00, 0x10, 0x83, 0x3e, 0x7f])
    let password = "s3cr3t-pa55"

    /// What SideStore does: fill the template's placeholders and open the result.
    func callback(from importURL: URL, cert: String, password: String) throws -> URL {
        let items = try #require(URLComponents(url: importURL, resolvingAgainstBaseURL: false)?.queryItems)
        let template = try #require(items.first { $0.name == "callback_template" }?.value)
        let filled = template
            .replacingOccurrences(of: "$(BASE64_CERT)", with: cert)
            .replacingOccurrences(of: "$(PASSWORD)", with: password)
        return try #require(URL(string: filled))
    }

    func pct(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    }

    @Test func importURLAsksSideStoreForOurCallback() throws {
        let url = CertificateCallback.importURL(callbackScheme: "appwright")
        #expect(url.scheme == "sidestore")
        #expect(url.host == "certificate")
        let template = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "callback_template" }?.value
        #expect(template == "appwright://certificate?cert=$(BASE64_CERT)&password=$(PASSWORD)")
    }

    @Test func roundTripsThroughTheTemplate() throws {
        let importURL = CertificateCallback.importURL(callbackScheme: "appwright")
        let url = try callback(from: importURL, cert: pct(p12.base64EncodedString()), password: pct(password))
        let cert = try CertificateCallback.parse(url).get()
        #expect(cert == ImportedCertificate(p12: p12, password: password))
    }

    @Test func percentEncodedPlusAndSlashSurvive() throws {
        let b64 = p12.base64EncodedString()
        #expect(b64.contains("+") && b64.contains("/"))
        let encoded = b64.replacingOccurrences(of: "+", with: "%2B").replacingOccurrences(of: "/", with: "%2F")
        let url = try #require(URL(string: "appwright://certificate?cert=\(encoded)&password=\(password)"))
        #expect(try CertificateCallback.parse(url).get().p12 == p12)
    }

    @Test func rawPlusIsNotTreatedAsSpace() throws {
        let url = try #require(URL(string: "appwright://certificate?cert=\(p12.base64EncodedString())&password=\(password)"))
        #expect(try CertificateCallback.parse(url).get().p12 == p12)
    }

    @Test(arguments: [
        ("other://certificate?cert=AAAA&password=x", CertificateCallbackError.wrongScheme),
        ("appwright://open?cert=AAAA&password=x", .wrongHost),
        ("appwright://certificate?password=x", .missingCertificate),
        ("appwright://certificate?cert=AAAA", .missingPassword),
        ("appwright://certificate?cert=not*base64&password=x", .invalidBase64),
        ("appwright://certificate?cert=QUJD%0A&password=x", .invalidBase64),
        ("appwright://certificate?cert=&password=x", .emptyCertificate),
    ])
    func rejectsMalformedCallbacks(_ raw: String, _ expected: CertificateCallbackError) throws {
        let url = try #require(URL(string: raw))
        #expect(CertificateCallback.parse(url) == .failure(expected))
    }

    @Test func errorsAndValuesNeverRevealSecrets() throws {
        let b64 = p12.base64EncodedString()
        let errorURLs = [
            "appwright://open?cert=\(pct(b64))&password=\(password)",
            "appwright://certificate?cert=*\(pct(b64))&password=\(password)",
        ]
        for raw in errorURLs {
            let url = try #require(URL(string: raw))
            guard case .failure(let error) = CertificateCallback.parse(url) else {
                Issue.record("expected failure for \(raw)"); continue
            }
            for text in [String(describing: error), error.localizedDescription, String(reflecting: error)] {
                #expect(!text.contains(password))
                #expect(!text.contains(b64.prefix(6)))
            }
        }
        let cert = ImportedCertificate(p12: p12, password: password)
        for text in [String(describing: cert), String(reflecting: cert)] {
            #expect(!text.contains(password))
            #expect(!text.contains(b64.prefix(6)))
        }
    }
}

@Suite struct SigningStoreTests {
    func template(_ url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "callback_template" }?.value
    }

    @Test func altStoreImportURLTargetsAltStoreClassic() {
        let url = CertificateCallback.importURL(for: .altStore, callbackScheme: "appwright")
        #expect(url.scheme == "altstore-classic")
        #expect(url.host == "certificate")
        #expect(template(url) == "appwright://certificate?cert=$(BASE64_CERT)&password=$(PASSWORD)")
    }

    @Test func sideStoreImportURLIsByteIdenticalToTheLegacyURL() {
        #expect(CertificateCallback.importURL(for: .sideStore, callbackScheme: "appwright").absoluteString
            == "sidestore://certificate?callback_template=appwright%3A%2F%2Fcertificate%3Fcert%3D%24%28BASE64%5FCERT%29%26password%3D%24%28PASSWORD%29")
        #expect(CertificateCallback.importURL(callbackScheme: "appwright")
            == CertificateCallback.importURL(for: .sideStore, callbackScheme: "appwright"))
    }

    @Test(arguments: SigningStore.allCases)
    func filledTemplateParsesForEveryStore(_ store: SigningStore) throws {
        let p12 = Data([0xfb, 0xff, 0xbf, 0x00])
        let filled = try #require(template(CertificateCallback.importURL(for: store)))
            .replacingOccurrences(of: "$(BASE64_CERT)", with: p12.base64EncodedString().addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)
            .replacingOccurrences(of: "$(PASSWORD)", with: "pw")
        let cert = try CertificateCallback.parse(try #require(URL(string: filled))).get()
        #expect(cert == ImportedCertificate(p12: p12, password: "pw"))
    }

    @Test func storeMetadata() {
        #expect(SigningStore.sideStore.displayName == "SideStore")
        #expect(SigningStore.altStore.displayName == "AltStore")
        #expect(SigningStore.sideStore.certificateScheme == "sidestore")
        #expect(SigningStore.altStore.certificateScheme == "altstore-classic")
        #expect(SigningStore.sideStore.installedTypePrefix == "io.sidestore.Installed.")
        #expect(SigningStore.altStore.installedTypePrefix == "io.altstore.Installed.")
        #expect(SigningStore.sideStore.querySchemes == ["sidestore"])
        #expect(SigningStore.altStore.querySchemes == ["altstore-classic", "altstore"])
    }
}
