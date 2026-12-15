import Testing
import Foundation
@testable import EditRunKit

@Suite struct EndpointURLValidatorTests {
    @Test(arguments: [
        "https://api.example.com/v1",
        "https://my-proxy.example.com:8443/anthropic",
        "https://8.8.8.8/v1",
        "http://localhost:11434/v1",
        "http://LOCALHOST:1234/v1",
        "http://127.0.0.1:8080/v1",
        "http://127.8.9.10/v1",
        "http://[::1]:8000/v1",
        "http://10.0.0.5:4000",
        "http://172.16.0.1/v1",
        "http://172.31.255.254/v1",
        "http://192.168.1.20:1234/v1",
        "http://169.254.10.10/v1",
        "http://[fd12:3456::1]:8000/v1",
        "http://[fe80::1]/v1",
        "http://studio-mac.local:11434/v1",
        "  https://api.example.com/v1  ",
    ])
    func accepts(_ text: String) {
        #expect((try? EndpointURLValidator.validate(text).get()) != nil, "\(text)")
    }

    @Test(arguments: [
        ("", EndpointURLValidator.Rejection.malformed),
        ("not a url", .malformed),
        ("api.example.com/v1", .malformed),
        ("ftp://api.example.com", .unsupportedScheme),
        ("file:///etc/passwd", .unsupportedScheme),
        ("http://evil.com/v1", .insecureRemoteHost),
        ("http://8.8.8.8/v1", .insecureRemoteHost),
        ("http://172.32.0.1/v1", .insecureRemoteHost),
        ("http://192.169.0.1/v1", .insecureRemoteHost),
        ("http://0.0.0.0/v1", .insecureRemoteHost),
        ("http://10.0.0.1.nip.io/v1", .insecureRemoteHost),
        ("http://localhost.evil.com/v1", .insecureRemoteHost),
        ("http://167772161/v1", .insecureRemoteHost),
        ("http://[2001:4860::8888]/v1", .insecureRemoteHost),
        ("https://user:pass@api.example.com/v1", .credentials),
        ("https://api.example.com/v1?key=1", .queryOrFragment),
        ("https://api.example.com/v1#x", .queryOrFragment),
    ])
    func rejects(_ text: String, _ reason: EndpointURLValidator.Rejection) {
        #expect(EndpointURLValidator.validate(text) == .failure(reason), "\(text)")
    }

    @Test func aTrailingSlashIsDropped() throws {
        #expect(try EndpointURLValidator.validate("http://localhost:11434/v1/").get().absoluteString == "http://localhost:11434/v1")
    }

    @Test func everyRejectionSaysWhatToFix() {
        let reasons: [EndpointURLValidator.Rejection] = [.malformed, .unsupportedScheme, .credentials, .queryOrFragment,
                                                         .insecureRemoteHost]
        #expect(Set(reasons.map(\.message)).count == reasons.count)
    }
}
