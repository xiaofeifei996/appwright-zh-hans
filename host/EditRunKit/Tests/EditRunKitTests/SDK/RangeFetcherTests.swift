import Foundation
import Testing
@testable import EditRunKit

@Suite struct RangeFetcherTests {
    static let secret = "s3cr3t-ADC-cookie-value-9f8e7d"
    private let cookie = AppleDownloadCookie(name: "ADCDownloadAuth", value: RangeFetcherTests.secret)!
    private let index: SDKIndex
    private let xip: Data

    init() throws {
        index = try SDKIndex.decode(SDKFixture.indexBytes())
        xip = try SDKFixture.xip()
    }

    private func transport(for url: URL) -> URLSessionRangeTransport {
        URLSessionRangeTransport(configure: LocalRangeServer.configure, cookieScope: CookieScope(origin: url))
    }

    private func fetch(_ url: URL, sink: RecordingSink = RecordingSink(), requests: [RangeRequest]? = nil,
                       transport: (any RangeTransport)? = nil) async throws -> RecordingSink {
        let fetcher = RangeFetcher(transport: transport ?? self.transport(for: url), url: url)
        try await fetcher.fetch(requests ?? FetchPlan.make(index: index, journal: InstallJournal()), index: index, cookie: cookie,
                                sink: { sink }, progress: { _ in })
        return sink
    }

    @Test func fetchesEveryFileThroughMergedRangeRequests() async throws {
        let url = LocalRangeServer.serve(xip)
        let sink = try await fetch(url)
        #expect(Set(sink.outputs.filter(\.closed).map(\.path)) == Set(index.files.map(\.path)))
        let requests = LocalRangeServer.requests(for: url)
        #expect(requests.count == index.runs.count)
        #expect(Set(requests.compactMap(\.range)) == Set(index.runs.map { "bytes=\($0.byteRange.lowerBound)-\($0.byteRange.upperBound - 1)" }))
        #expect(requests.allSatisfy { $0.cookie == "ADCDownloadAuth=\(Self.secret)" && $0.acceptEncoding == "identity" })
    }

    @Test func expiredSessionSurfacesSessionExpired() async throws {
        let url = LocalRangeServer.serve(xip, fault: .status(403))
        await #expect(throws: SDKDownloadError.sessionExpired) { try await fetch(url) }
    }

    @Test func loginRedirectSurfacesSessionExpired() async throws {
        let url = LocalRangeServer.serve(xip, fault: .redirect("https://idmsa.apple.com/IDMSWebAuth/signin"))
        await #expect(throws: SDKDownloadError.sessionExpired) { try await fetch(url) }
    }

    @Test func agreementRedirectClassified() async throws {
        let url = LocalRangeServer.serve(xip, fault: .redirect("https://developer.apple.com/terms/"))
        await #expect(throws: SDKDownloadError.agreementRequired(URL(string: "https://developer.apple.com/terms/")!)) { try await fetch(url) }
    }

    @Test func aServerIgnoringRangeSurfacesRangeUnsupported() async throws {
        let url = LocalRangeServer.serve(xip, fault: .ignoreRange)
        await #expect(throws: SDKDownloadError.rangeUnsupported) { try await fetch(url) }
    }

    @Test func aDroppedConnectionSurfacesOfflineAndDiscardsThePartialFile() async throws {
        // Drop inside Big.h, which spans raw chunks: the file is open when the connection goes.
        let first = FetchPlan.make(index: index, journal: InstallJournal())[0]
        let big = try #require(first.files.first { $0.path.hasSuffix("Big.h") })
        let middle = index.dataEnd(of: big)! - big.size! / 2
        let inside = try #require(first.chunks.first { $0.uoff <= middle && middle < $0.uoff + $0.ulen })
        #expect(inside.raw, "the fixture should hold Big.h's middle in a raw chunk")
        let dropAt = inside.off - first.byteRange.lowerBound + (middle - inside.uoff)
        let transport = FixtureTransport(data: xip, drops: [first.byteRange.lowerBound: dropAt])
        let sink = RecordingSink()
        await #expect(throws: SDKDownloadError.offline) {
            try await fetch(URL(string: "https://fixture.test/x.xip")!, sink: sink, requests: [first], transport: transport)
        }
        #expect(sink.outputs.allSatisfy { $0.closed || $0.discarded })
        #expect(sink.outputs.contains { $0.path == big.path && $0.discarded })
    }

    @Test func aLostConnectionOverURLSessionSurfacesOffline() async throws {
        let url = LocalRangeServer.serve(xip, fault: .dropAfter(100))
        await #expect(throws: SDKDownloadError.offline) { try await fetch(url) }
    }

    @Test(arguments: [1, 2, 4]) func neverMoreInFlightThanTheConfiguredConcurrency(concurrency: Int) async throws {
        let counting = FixtureTransport(data: xip)
        let requests = Array(repeating: FetchPlan.make(index: index, journal: InstallJournal()), count: 6).flatMap { $0 }
        let fetcher = RangeFetcher(transport: counting, url: URL(string: "https://counting.test/x.xip")!, concurrency: concurrency)
        try await fetcher.fetch(requests, index: index, cookie: cookie, sink: { RecordingSink() }, progress: { _ in })
        #expect(await counting.calls == requests.count)
        let peak = await counting.maxInFlight
        #expect(peak <= concurrency)
        if concurrency > 1 { #expect(peak > 1, "requests should overlap") }
    }

    @Test func aRunLongerThanTheWindowIsFetchedInConsecutiveBoundedRanges() async throws {
        let window = 1000
        let transport = FixtureTransport(data: xip)
        let plan = FetchPlan.make(index: index, journal: InstallJournal())
        let fetcher = RangeFetcher(transport: transport, url: URL(string: "https://window.test/x.xip")!, concurrency: 1, window: window)
        let sink = RecordingSink()
        try await fetcher.fetch(plan, index: index, cookie: cookie, sink: { sink }, progress: { _ in })
        #expect(Set(sink.outputs.filter(\.closed).map(\.path)) == Set(index.files.map(\.path)))
        let ranges = await transport.ranges
        #expect(ranges.allSatisfy { $0.count <= window })
        for request in plan {
            let parts = ranges.filter { request.byteRange.contains($0.lowerBound) }
            #expect(parts.first?.lowerBound == request.byteRange.lowerBound)
            #expect(parts.last?.upperBound == request.byteRange.upperBound)
            #expect(zip(parts, parts.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound }, "consecutive, no gaps or overlaps")
        }
        #expect(ranges.count > plan.count)
    }

    @Test func cookieNeverAppearsInErrorsOrDescriptions() {
        let errors: [SDKDownloadError] = [.sessionExpired, .agreementRequired(URL(string: "https://developer.apple.com/terms/")!), .offline,
                                          .insufficientStorage(needed: 1, available: 0), .checksumMismatch("a.h"), .rangeUnsupported,
                                          .server(500), .unexpectedResponse(302), .corruptDownload, .indexUnavailable, .updateRequired, .writeFailed, .cancelled]
        var texts = errors.flatMap { ["\($0)", String(reflecting: $0), $0.localizedDescription, $0.message] }
        var dumped = ""
        dump(cookie, to: &dumped)
        texts += ["\(cookie)", String(reflecting: cookie), cookie.description, cookie.debugDescription, dumped,
                  String(describing: Mirror(reflecting: cookie).children.map { "\($0.label ?? ""):\($0.value)" })]
        for text in texts { #expect(!text.contains(Self.secret), "\(text)") }
        #expect(cookie.description == "<redacted>")
    }

    @Test func rejectsCookieValuesThatCouldInjectHeaders() {
        #expect(AppleDownloadCookie(name: "ADCDownloadAuth", value: "a\r\nX-Evil: 1") == nil)
        #expect(AppleDownloadCookie(name: "ADCDownloadAuth", value: "a;b") == nil)
        #expect(AppleDownloadCookie(name: "ADCDownloadAuth", value: "") == nil)
    }

    @Test func theSessionStoresNoCookiesOrCache() {
        let config = URLSessionRangeTransport.makeConfiguration()
        #expect(config.httpCookieStorage == nil)
        #expect(config.httpShouldSetCookies == false)
        #expect(config.urlCache == nil)
        #expect(config.urlCredentialStorage == nil)
    }

    @Test func redirectsToSignInTermsOrOtherHostsAreNotFollowed() {
        let origin = URL(string: "https://download.developer.apple.com/Developer_Tools/Xcode_27.2/Xcode_27.2.xip")!
        for target in ["https://idmsa.apple.com/IDMSWebAuth/signin", "https://developer.apple.com/terms/",
                       "https://developer.apple.com/account/", "https://evil.example/x.xip", "http://cdn.apple.com/x.xip"] {
            var request = URLRequest(url: URL(string: target)!)
            request.setValue("ADCDownloadAuth=\(Self.secret)", forHTTPHeaderField: "Cookie")
            #expect(RedirectPolicy.follow(request, origin: origin, cookieScope: .appleDownloads) == nil, "\(target)")
        }
    }

    @Test func aDownloadRedirectWithinAppleIsFollowedWithTheCookie() throws {
        let origin = URL(string: "https://developer.apple.com/services-account/download?path=/Developer_Tools/Xcode_27.2/Xcode_27.2.xip")!
        var request = URLRequest(url: URL(string: "https://download.developer.apple.com/Developer_Tools/Xcode_27.2/Xcode_27.2.xip")!)
        request.setValue("ADCDownloadAuth=\(Self.secret)", forHTTPHeaderField: "Cookie")
        request.setValue("bytes=0-9", forHTTPHeaderField: "Range")
        let next = try #require(RedirectPolicy.follow(request, origin: origin, cookieScope: .appleDownloads))
        #expect(next.value(forHTTPHeaderField: "Range") == "bytes=0-9")
        #expect(next.value(forHTTPHeaderField: "Cookie") == "ADCDownloadAuth=\(Self.secret)")
    }

    @Test func aRedirectToAnotherAppleHostDropsTheCookie() throws {
        let origin = URL(string: "https://download.developer.apple.com/Developer_Tools/Xcode_27.2/Xcode_27.2.xip")!
        var request = URLRequest(url: URL(string: "https://cdn.apple.com/Developer_Tools/Xcode_27.2/Xcode_27.2.xip")!)
        request.setValue("ADCDownloadAuth=\(Self.secret)", forHTTPHeaderField: "Cookie")
        request.setValue("bytes=0-9", forHTTPHeaderField: "Range")
        let next = try #require(RedirectPolicy.follow(request, origin: origin, cookieScope: .appleDownloads))
        #expect(next.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(next.value(forHTTPHeaderField: "Range") == "bytes=0-9")
    }

    @Test func theCookieGoesOnlyOverHTTPSToTheDownloadHost() {
        let withCookie = { (url: String) in
            URLSessionRangeTransport.makeRequest(url: URL(string: url)!, range: 0..<10, cookie: self.cookie, scope: .appleDownloads)
                .value(forHTTPHeaderField: "Cookie")
        }
        #expect(withCookie("https://download.developer.apple.com/x.xip") == "ADCDownloadAuth=\(Self.secret)")
        for url in ["http://download.developer.apple.com/x.xip", "https://developer.apple.com/x.xip",
                    "https://download.developer.apple.com.evil.example/x.xip", "https://cdn.apple.com/x.xip"] {
            #expect(withCookie(url) == nil, "\(url)")
        }
    }

    @Test func anUnfollowedRedirectToAnotherHostSurfacesAsUnexpected() async throws {
        let url = LocalRangeServer.serve(xip, fault: .redirect("https://evil.example/x.xip"))
        await #expect(throws: SDKDownloadError.unexpectedResponse(302)) { try await fetch(url) }
    }
}

/// Serves fixture ranges without URLSession, recording each requested range. Each call is held
/// open for a few scheduler turns so an unbounded fetcher would have every request in flight
/// at once. `drops` maps a request's first byte to how many body bytes it gets before the
/// connection is lost (URLProtocol stubs can't deliver data before a failure). Keyed by range,
/// not call order, because concurrent requests start in any order.
actor FixtureTransport: RangeTransport {
    let data: Data
    let drops: [Int: Int]
    /// Every call fails before any body: a connection that can't be made, or an HTTP status.
    let failure: URLError.Code?
    let status: Int
    private(set) var ranges: [Range<Int>] = []
    private(set) var maxInFlight = 0
    private var inFlight = 0

    init(data: Data, drops: [Int: Int] = [:], failure: URLError.Code? = nil, status: Int = 206) {
        self.data = data; self.drops = drops; self.failure = failure; self.status = status
    }

    var calls: Int { ranges.count }

    nonisolated func bytes(url: URL, range: Range<Int>, cookie: AppleDownloadCookie) async throws -> RangeResponse {
        await begin(range)
        for _ in 0..<50 { await Task.yield() }
        await end()
        if let failure { throw URLError(failure) }
        let body = data.subdata(in: range)
        let cut = drops[range.lowerBound]
        let info = ResponseInfo(status: status, contentRange: "bytes \(range.lowerBound)-\(range.upperBound - 1)/\(data.count)",
                                location: nil, contentType: nil)
        return RangeResponse(info: info, body: AsyncThrowingStream { continuation in
            if let cut {
                continuation.yield(body.prefix(cut))
                continuation.finish(throwing: URLError(.networkConnectionLost))
            } else {
                continuation.yield(body)
                continuation.finish()
            }
        })
    }

    private func begin(_ range: Range<Int>) {
        ranges.append(range); inFlight += 1; maxInFlight = max(maxInFlight, inFlight)
    }
    private func end() { inFlight -= 1 }
}
