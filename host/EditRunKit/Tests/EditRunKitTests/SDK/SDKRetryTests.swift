import Foundation
import Testing
@testable import EditRunKit

/// Network drops are retried per run from the journal, with backoff through an injected sleep.
@Suite struct SDKRetryTests {
    private struct Session: AppleSessionProvider {
        func downloadCookie() async throws -> AppleDownloadCookie { AppleDownloadCookie(name: "ADCDownloadAuth", value: "test-cookie")! }
    }
    private struct Bytes: SDKIndexSource { let data: Data; func bytes() async throws -> Data { data } }
    private struct Space: FreeSpaceProvider { func availableBytes(at url: URL) throws -> Int { 1 << 40 } }

    /// Records each backoff instead of sleeping.
    final class Sleeps: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [Duration] = []
        var all: [Duration] { lock.lock(); defer { lock.unlock() }; return recorded }
        func sleep(_ duration: Duration) async throws { lock.lock(); recorded.append(duration); lock.unlock() }
    }

    private let dir: TempDir
    private let index: SDKIndex
    private let xip: Data
    private let pin: SDKCatalog.Pin
    private let sleeps = Sleeps()

    init() throws {
        dir = try TempDir("retry")
        index = try SDKIndex.decode(SDKFixture.indexBytes())
        xip = try SDKFixture.xip()
        pin = SDKCatalog.Pin(sdkName: "iphoneos", sdkVersion: "99.0", indexSHA256: try SDKFixture.indexSHA256(), resourceName: "sample-index")
    }

    private func installer(_ transport: any RangeTransport, concurrency: Int = 4) throws -> SDKInstaller {
        let config = SDKDownloadConfig(concurrency: concurrency, retry: RetryPolicy(sleep: sleeps.sleep))
        return SDKInstaller(loader: SDKIndexLoader(bundled: Bytes(data: try SDKFixture.indexBytes()), remote: nil, pin: pin),
                            session: Session(), transport: transport, sdkRoot: dir.url, freeSpace: Space(), config: config)
    }

    @Test func aDroppedRunResumesFromTheJournalWithoutSurfacingAnError() async throws {
        let first = FetchPlan.make(index: index, journal: InstallJournal())[0]
        let big = try #require(first.files.first { $0.path.hasSuffix("Big.h") })
        let middle = index.dataEnd(of: big)! - big.size! / 2
        let inside = try #require(first.chunks.first { $0.uoff <= middle && middle < $0.uoff + $0.ulen && $0.raw })
        let transport = FixtureTransport(data: xip, drops: [first.byteRange.lowerBound: inside.off - first.byteRange.lowerBound + (middle - inside.uoff)])

        try await installer(transport).start()

        #expect(sleeps.all == [RetryPolicy.standard.delays[0]])
        let retried = await transport.ranges.filter { first.byteRange.contains($0.lowerBound) }
        #expect(retried.count == 2)
        #expect(retried.last?.lowerBound == index.chunks.first { $0.i == big.chunk }!.off, "resumes at the chunk holding Big.h's header")
        #expect(retried.last?.upperBound == first.byteRange.upperBound)
    }

    @Test func givesUpAfterThreeRetriesWithGrowingBackoff() async throws {
        let transport = FixtureTransport(data: xip, failure: .networkConnectionLost)
        await #expect(throws: SDKDownloadError.offline) { try await installer(transport, concurrency: 1).start() }
        #expect(await transport.calls == 4)
        #expect(sleeps.all == RetryPolicy.standard.delays)
        #expect(sleeps.all == sleeps.all.sorted() && Set(sleeps.all).count == 3)
    }

    @Test func serverErrorsAreRetriedButAnExpiredSessionIsNot() async throws {
        let busy = FixtureTransport(data: xip, status: 503)
        await #expect(throws: SDKDownloadError.server(503)) { try await installer(busy, concurrency: 1).start() }
        #expect(await busy.calls == 4)

        let expired = FixtureTransport(data: xip, status: 403)
        let before = sleeps.all.count
        await #expect(throws: SDKDownloadError.sessionExpired) { try await installer(expired, concurrency: 1).start() }
        #expect(await expired.calls == 1)
        #expect(sleeps.all.count == before)
    }

    @Test func resumingARequestKeepsItsFilesAndDropsDoneChunks() {
        let first = FetchPlan.make(index: index, journal: InstallJournal())[0]
        let done = InstallJournal(completed: Set(first.files.prefix(2).map(\.path)))
        let resumed = FetchPlan.resume(first, index: index, journal: done)
        #expect(resumed?.files == Array(first.files.dropFirst(2)))
        #expect(resumed?.byteRange.upperBound == first.byteRange.upperBound)
        #expect(FetchPlan.resume(first, index: index, journal: InstallJournal(completed: Set(first.files.map(\.path)))) == nil)
    }
}
