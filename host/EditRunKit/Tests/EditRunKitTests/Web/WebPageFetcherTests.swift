import Testing
import Foundation
@testable import EditRunKit

private let publicResolver = FakeResolver(table: ["example.com": [IPAddress.parseLiteral("93.184.216.34")!],
                                                   "other.example.net": [IPAddress.parseLiteral("93.184.216.35")!]])

private func html(_ text: String, type: String? = "text/html; charset=utf-8", remote: IPAddress? = publicPeer) -> AssetHop {
    .body(status: 200, contentLength: nil, contentType: type, chunks: chunkStream([Data(text.utf8)]), remoteAddress: { remote })
}

@Suite struct WebPageFetcherTests {
    private func make(sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) },
                      _ respond: @escaping @Sendable (URL) throws -> AssetHop) -> WebPageFetcher {
        WebPageFetcher(fetcher: ScriptedFetcher(respond: respond), resolver: publicResolver, sleep: sleep)
    }

    private func failure(_ result: Result<FetchedPage, WebReadError>) -> String? {
        if case .failure(let error) = result { return error.message }
        return nil
    }

    @Test func aPublicHTMLPageComesBackAsTextWithItsFinalURL() async {
        let fetcher = make { _ in html("<html><body>hi</body></html>") }
        guard case .success(let page) = await fetcher.fetch(URL(string: "https://example.com/a#frag")!) else { Issue.record("failed"); return }
        #expect(page.kind == .html)
        #expect(page.text.contains("hi"))
        #expect(page.finalURL.absoluteString == "https://example.com/a#frag")
        #expect(page.bytes == "<html><body>hi</body></html>".utf8.count)
    }

    @Test(arguments: [";", " ; ", ";charset=utf-8"])
    func aContentTypeWithNoMediaTypeIsTreatedAsMissingAndTheBodyIsSniffed(header: String) async {
        let fetcher = make { _ in html("<!doctype html><html><body>hi</body></html>", type: header) }
        guard case .success(let page) = await fetcher.fetch(URL(string: "https://example.com/a")!) else { Issue.record("failed"); return }
        #expect(page.kind == .html)
    }

    @Test(arguments: ["http://example.com/a", "https://10.0.0.1/a", "https://localhost/a", "https://user:pw@example.com/a"])
    func unsafeURLsAreRefusedBeforeAnyRequest(url: String) async {
        let fetcher = make { _ in Issue.record("fetched"); return html("") }
        #expect(failure(await fetcher.fetch(URL(string: url)!)) != nil)
    }

    @Test func aRedirectToAPrivateAddressIsRefused() async {
        let fetcher = make { url in
            url.host == "example.com" ? .redirect(status: 302, location: "https://10.0.0.1/admin") : html("secret")
        }
        let message = failure(await fetcher.fetch(URL(string: "https://example.com/a")!))
        #expect(message?.contains("10.0.0.1") == true)
    }

    @Test func aRelativeRedirectIsFollowedAndReportedAsTheFinalURL() async {
        let fetcher = make { url in
            url.path == "/old" ? .redirect(status: 301, location: "/new") : html("<html>new</html>")
        }
        guard case .success(let page) = await fetcher.fetch(URL(string: "https://example.com/old")!) else { Issue.record("failed"); return }
        #expect(page.finalURL.absoluteString == "https://example.com/new")
    }

    @Test func aFourthRedirectIsRefused() async {
        let fetcher = make { url in
            let n = Int(url.lastPathComponent) ?? 0
            return .redirect(status: 302, location: "/\(n + 1)")
        }
        #expect(failure(await fetcher.fetch(URL(string: "https://example.com/0")!))?.contains("redirect") == true)
    }

    @Test func anImageIsRefusedAndTheErrorNamesTheType() async {
        let fetcher = make { _ in html("x", type: "image/png") }
        #expect(failure(await fetcher.fetch(URL(string: "https://example.com/a.png")!))?.contains("image/png") == true)
    }

    @Test(arguments: [("text/plain", PageKind.text), ("text/markdown", .markdown), ("application/json", .json), ("TEXT/HTML;charset=utf-8", .html)])
    func theAllowedTypesAreAccepted(type: String, kind: PageKind) async {
        let fetcher = make { _ in html("body", type: type) }
        guard case .success(let page) = await fetcher.fetch(URL(string: "https://example.com/a")!) else { Issue.record("failed \(type)"); return }
        #expect(page.kind == kind)
    }

    @Test func aMissingContentTypeCountsAsHTMLOnlyWhenTheBodyLooksLikeIt() async {
        let sniffed = make { _ in html("\n  <!DOCTYPE html><p>x</p>", type: nil) }
        guard case .success(let page) = await sniffed.fetch(URL(string: "https://example.com/a")!) else { Issue.record("failed"); return }
        #expect(page.kind == .html)
        let opaque = make { _ in html("\u{1}\u{2}binary", type: nil) }
        #expect(failure(await opaque.fetch(URL(string: "https://example.com/a")!)) != nil)
    }

    @Test func aBodyOverTwoMegabytesIsRefusedWhileStreaming() async {
        let big = Data(repeating: 0x61, count: 1 << 20)
        let fetcher = make { _ in
            .body(status: 200, contentLength: nil, contentType: "text/html", chunks: chunkStream([big, big, big]), remoteAddress: { publicPeer })
        }
        #expect(failure(await fetcher.fetch(URL(string: "https://example.com/a")!))?.contains("2 MB") == true)
    }

    @Test func aDeclaredLengthOverTheCapIsRefusedWithoutReading() async {
        let fetcher = make { _ in
            .body(status: 200, contentLength: 3 << 20, contentType: "text/html", chunks: chunkStream([Data([1])]), remoteAddress: { publicPeer })
        }
        #expect(failure(await fetcher.fetch(URL(string: "https://example.com/a")!))?.contains("2 MB") == true)
    }

    @Test(arguments: [IPAddress.parseLiteral("10.0.0.5"), nil])
    func aBlockedOrMissingPeerFailsClosed(peer: IPAddress?) async {
        let fetcher = make { _ in html("<html>x</html>", remote: peer) }
        #expect(failure(await fetcher.fetch(URL(string: "https://example.com/a")!)) != nil)
    }

    @Test func aNon200AnswerIsAnErrorThatNamesTheStatus() async {
        let fetcher = make { _ in .body(status: 404, contentLength: nil, contentType: "text/html", chunks: chunkStream([Data("secret".utf8)]), remoteAddress: { publicPeer }) }
        let message = failure(await fetcher.fetch(URL(string: "https://example.com/a")!))
        #expect(message?.contains("404") == true)
        #expect(message?.contains("secret") == false)
    }

    @Test func aSlowServerTimesOutOnTheInjectedClock() async {
        let fetcher = make(sleep: { _ in }) { _ in
            .body(status: 200, contentLength: nil, contentType: "text/html", chunks: chunkStream([], hang: true), remoteAddress: { publicPeer })
        }
        #expect(failure(await fetcher.fetch(URL(string: "https://example.com/a")!))?.contains("15 seconds") == true)
    }

    @Test func aWindows1252PageIsDecodedFromItsMetaCharset() async {
        let bytes = Data("<html><head><meta charset=\"windows-1252\"></head><body>caf".utf8) + Data([0xE9]) + Data("</body></html>".utf8)
        let fetcher = make { _ in
            .body(status: 200, contentLength: nil, contentType: "text/html", chunks: chunkStream([bytes]), remoteAddress: { publicPeer })
        }
        guard case .success(let page) = await fetcher.fetch(URL(string: "https://example.com/a")!) else { Issue.record("failed"); return }
        #expect(page.text.contains("café"))
    }

    @Test func theHeaderCharsetWinsAndBadBytesDecodeLossily() async {
        let latin = Data("caf".utf8) + Data([0xE9])
        let viaHeader = make { _ in
            .body(status: 200, contentLength: nil, contentType: "text/plain; charset=iso-8859-1", chunks: chunkStream([latin]), remoteAddress: { publicPeer })
        }
        guard case .success(let a) = await viaHeader.fetch(URL(string: "https://example.com/a")!) else { Issue.record("failed"); return }
        #expect(a.text == "café")
        let lossy = make { _ in
            .body(status: 200, contentLength: nil, contentType: "text/plain", chunks: chunkStream([latin]), remoteAddress: { publicPeer })
        }
        guard case .success(let b) = await lossy.fetch(URL(string: "https://example.com/a")!) else { Issue.record("failed"); return }
        #expect(b.text.hasPrefix("caf"))
    }
}
