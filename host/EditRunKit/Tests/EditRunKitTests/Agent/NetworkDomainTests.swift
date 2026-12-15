import Testing
import Foundation
@testable import EditRunKit

struct NetworkDomainTests {
    private func parsed(_ raw: String) -> NetworkDomain? {
        if case .success(let domain) = NetworkDomain.parse(raw) { domain } else { nil }
    }

    @Test(arguments: [
        ("api.open-meteo.com", "api.open-meteo.com"),
        ("komga.local:25600", "komga.local:25600"),
        ("  API.Open-Meteo.COM  ", "api.open-meteo.com"),
        ("192.168.1.20", "192.168.1.20"),
        ("192.168.1.20:8080", "192.168.1.20:8080"),
        ("localhost:3000", "localhost:3000"),
        ("[::1]:8080", "[::1]:8080"),
        ("[FE80::1]", "[fe80::1]"),
        ("::1", "[::1]"),
        ("example.com:0443", "example.com:443"),
    ])
    func normalizesValidDomains(raw: String, normalized: String) {
        #expect(parsed(raw)?.value == normalized)
    }

    @Test(arguments: [
        "", "   ", "https://example.com", "example.com/path", "example.com/", "*.example.com", "example.*",
        "exa mple.com", "example.com?x=1", "example.com#top", "user@example.com", "example.com:", "example.com:0",
        "example.com:65536", "example.com:http", "example..com", ".example.com", "example.com.", "-bad.example.com",
        "bad-.example.com", "300.1.1.1", "1.2.3", "192.168.01.1", "[::1", "::1]", "[::1]:", "[nope]", "exämple.com",
        "a:b:c:d", "[::1]x",
    ])
    func rejectsInvalidDomains(raw: String) {
        if case .success(let domain) = NetworkDomain.parse(raw) { Issue.record("accepted \(raw) as \(domain.value)") }
    }

    @Test func splitsHostAndPort() {
        let domain = parsed("komga.local:25600")
        #expect(domain?.host == "komga.local")
        #expect(domain?.port == 25600)
        #expect(parsed("[fe80::1]:99")?.host == "fe80::1")
        #expect(parsed("example.com")?.port == nil)
    }

    @Test(arguments: [
        "komga.local", "komga.local:25600", "Printer.LOCAL", "localhost", "app.localhost", "127.0.0.1", "10.1.2.3",
        "172.16.0.1", "172.31.255.255", "192.168.0.1", "169.254.1.1", "[::1]", "[fe80::abcd]", "[fd12:3456::1]",
    ])
    func classifiesLocalAddresses(raw: String) {
        #expect(parsed(raw)?.isLocal == true)
    }

    @Test(arguments: [
        "api.open-meteo.com", "example.local.com", "8.8.8.8", "172.15.0.1", "172.32.0.1", "192.169.0.1",
        "11.0.0.1", "169.255.0.1", "[2001:4860:4860::8888]", "notlocal",
    ])
    func classifiesPublicAddresses(raw: String) {
        #expect(parsed(raw)?.isLocal == false)
    }
}
