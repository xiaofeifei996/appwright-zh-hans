import Testing
import Foundation
@testable import EditRunKit

struct FakeResolver: HostResolving {
    var table: [String: [IPAddress]] = [:]
    func resolve(_ host: String) async throws -> [IPAddress] {
        guard let result = table[host] else { throw CocoaError(.fileNoSuchFile) }
        return result
    }
}

private func ip(_ text: String) -> IPAddress { IPAddress.parseLiteral(text)! }

@Suite struct AssetURLGuardTests {
    private func check(_ text: String, _ resolver: FakeResolver = FakeResolver()) async -> Result<URL, AssetDownloadError> {
        await AssetURLGuard.check(URL(string: text)!, resolver: resolver)
    }

    @Test(arguments: ["http://example.com/a.png", "https://localhost/a.png", "https://LOCALHOST./a.png", "https://app.localhost/a.png",
                      "https://printer.local/a.png", "https://10.1.2.3/a.png", "https://[::1]/a.png",
                      "https://[::ffff:192.168.0.1]/a.png", "https://2130706433/a.png", "https://0x7f.1/a.png",
                      "https://127.1/a.png", "https://017700000001/a.png", "https://169.254.169.254/a.png",
                      "https://100.64.0.1/a.png", "https://[fe80::1]/a.png", "https://[fd00::1]/a.png",
                      "https://[64:ff9b::7f00:1]/a.png", "https://0.0.0.0/a.png", "https://224.0.0.1/a.png",
                      "https://user:pw@example.com/a.png", "ftp://example.com/a.png", "file:///etc/passwd"])
    func rejectsUnsafeURLs(text: String) async {
        let resolver = FakeResolver(table: ["example.com": [ip("93.184.216.34")]])
        guard case .failure = await check(text, resolver) else {
            Issue.record("accepted \(text)"); return
        }
    }

    @Test func aHostnameResolvingToAPrivateAddressIsRejected() async {
        let result = await check("https://example.com/a.png", FakeResolver(table: ["example.com": [ip("192.168.1.5")]]))
        #expect(result == .failure(.blockedHost("example.com")))
        #expect(AssetDownloadError.blockedHost("example.com").message == "Download blocked: example.com resolves to a private address.")
    }

    @Test func oneBlockedAddressAmongPublicOnesRejectsTheHost() async {
        let result = await check("https://example.com/a.png", FakeResolver(table: ["example.com": [ip("93.184.216.34"), ip("10.0.0.1")]]))
        #expect(result == .failure(.blockedHost("example.com")))
    }

    @Test func aHostnameThatResolvesToNothingOrFailsIsRejected() async {
        #expect(await check("https://example.com/a.png", FakeResolver(table: ["example.com": []])) == .failure(.unresolvable("example.com")))
        #expect(await check("https://gone.example/a.png") == .failure(.unresolvable("gone.example")))
    }

    @Test func aPublicHostPasses() async throws {
        let url = URL(string: "https://upload.wikimedia.org/a.png")!
        let result = await check(url.absoluteString, FakeResolver(table: ["upload.wikimedia.org": [ip("208.80.154.240"), ip("2620:0:861:ed1a::1")]]))
        #expect(try result.get() == url)
    }

    @Test func literalParsingFollowsInetAtonButNotHostnames() {
        #expect(IPAddress.parseLiteral("2130706433") == .v4(0x7F00_0001))
        #expect(IPAddress.parseLiteral("0x7f.1") == .v4(0x7F00_0001))
        #expect(IPAddress.parseLiteral("127.1") == .v4(0x7F00_0001))
        #expect(IPAddress.parseLiteral("[::1]") != nil)
        #expect(IPAddress.parseLiteral("1.2.3.4.example.com") == nil)
        #expect(IPAddress.parseLiteral("example.com") == nil)
        #expect(IPAddress.parseLiteral("fe80::1%en0") == nil)
    }

    @Test func blockedRangesCoverTheirBoundaries() {
        #expect(ip("172.16.0.1").isBlocked && ip("172.31.255.255").isBlocked)
        #expect(!ip("172.15.255.255").isBlocked && !ip("172.32.0.0").isBlocked)
        #expect(!ip("100.63.255.255").isBlocked && !ip("100.128.0.0").isBlocked)
        #expect(!ip("8.8.8.8").isBlocked && !ip("2001:4860:4860::8888").isBlocked)
        #expect(ip("::").isBlocked && ip("::1").isBlocked && ip("ff02::1").isBlocked)
        #expect(ip("::ffff:8.8.8.8").isBlocked == false)
        #expect(ip("::ffff:127.0.0.1").isBlocked)
        #expect(ip("64:ff9b::808:808").isBlocked == false)
    }
}
