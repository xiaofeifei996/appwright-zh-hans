import Testing
import Foundation
@testable import EditRunKit

@Suite struct URLSessionAssetFetcherTests {
    @Test func theRequestCarriesOnlyAGenericUserAgentAndAccept() throws {
        let request = URLSessionAssetFetcher.makeRequest(URL(string: "https://example.com/a.png")!)
        #expect(request.allHTTPHeaderFields == ["User-Agent": "Appwright/1 (+https://github.com/blackpaw-studio/appwright)", "Accept": "*/*"])
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.httpShouldHandleCookies == false)
        #expect(request.httpMethod == "GET")
    }

    @Test func theConfigurationStoresNoCookiesCredentialsOrCache() {
        let configuration = URLSessionAssetFetcher.makeConfiguration()
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpCookieAcceptPolicy == .never)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.urlCredentialStorage == nil)
        #expect(configuration.urlCache == nil)
        #expect(configuration.timeoutIntervalForResource == 60)
    }

    @Test func remoteAddressTextBecomesAnIPAddress() {
        #expect(URLSessionAssetFetcher.address(from: "93.184.216.34") == .v4(0x5DB8_D822))
        #expect(URLSessionAssetFetcher.address(from: "fe80::1%en0") == IPAddress.parseLiteral("fe80::1"))
        #expect(URLSessionAssetFetcher.address(from: nil) == nil)
    }

    @Test(arguments: ["", "not-an-ip", "%en0", "999.1.1.1.1", "example.com"])
    func anUnparseableRemoteAddressIsNilSoTheDownloaderFailsClosed(text: String) {
        #expect(URLSessionAssetFetcher.address(from: text) == nil)
    }

    // MARK: Byte cap

    @Test func aFastResponseIsCutOffAtTheCapInsteadOfBufferingWithoutLimit() async throws {
        let limit = 100 * 1024
        let fetcher = URLSessionAssetFetcher(configure: { $0.protocolClasses = [FirehoseProtocol.self] })
        let hop = try await fetcher.get(URL(string: "https://firehose.test/big")!, maxBytes: limit)
        guard case .body(_, _, _, let chunks, _) = hop else { Issue.record("expected a body"); return }
        var delivered = 0
        var failure: Error?
        do { for try await chunk in chunks { delivered += chunk.count } } catch { failure = error }
        #expect(failure != nil, "the stream ended as if the whole body had arrived")
        // One byte past the cap, so the reader's own `> maxBytes` check refuses the body; never a whole coalesced buffer more.
        #expect(delivered == limit + 1, "\(delivered) bytes were delivered for a \(limit)-byte cap")
    }

    @Test func aBodyWithinTheCapIsDeliveredWhole() async throws {
        let fetcher = URLSessionAssetFetcher(configure: { $0.protocolClasses = [FirehoseProtocol.self] })
        let hop = try await fetcher.get(URL(string: "https://firehose.test/small")!, maxBytes: 10 * 1024 * 1024)
        guard case .body(_, _, _, let chunks, _) = hop else { Issue.record("expected a body"); return }
        var delivered = 0
        for try await chunk in chunks { delivered += chunk.count }
        #expect(delivered == FirehoseProtocol.smallBodyBytes)
    }
}

/// Answers any `https://firehose.test/...` request with a chunked body sent as fast as the loader takes it:
/// `/big` is far larger than any cap, `/small` is a few chunks.
final class FirehoseProtocol: URLProtocol, @unchecked Sendable {
    static let chunkBytes = 16 * 1024
    static let bigChunks = 4096
    static let smallChunks = 4
    static var smallBodyBytes: Int { smallChunks * chunkBytes }

    private let lock = NSLock()
    private var stopped = false

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "firehose.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let count = url.path == "/big" ? Self.bigChunks : Self.smallChunks
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/octet-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let chunk = Data(repeating: 0x41, count: Self.chunkBytes)
        DispatchQueue.global().async {
            for _ in 0..<count {
                if self.lock.withLock({ self.stopped }) { return }
                self.client?.urlProtocol(self, didLoad: chunk)
            }
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() { lock.withLock { stopped = true } }
}
