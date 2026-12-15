import Testing
import Foundation
@testable import EditRunKit

struct ScriptedFetcher: AssetFetching {
    let respond: @Sendable (URL) throws -> AssetHop
    func get(_ url: URL) async throws -> AssetHop { try respond(url) }
}

func chunkStream(_ chunks: [Data], thenFail error: (any Error)? = nil, hang: Bool = false) -> AsyncThrowingStream<Data, Error> {
    AsyncThrowingStream { continuation in
        for chunk in chunks { continuation.yield(chunk) }
        if let error { continuation.finish(throwing: error) } else if !hang { continuation.finish() }
    }
}

/// A public address, so a download passes the peer check unless a test says otherwise.
let publicPeer = IPAddress.parseLiteral("93.184.216.34")!

func okHop(_ chunks: [Data], length: Int? = nil, remote: IPAddress? = publicPeer, hang: Bool = false,
           thenFail error: (any Error)? = nil) -> AssetHop {
    .body(status: 200, contentLength: length, chunks: chunkStream(chunks, thenFail: error, hang: hang), remoteAddress: { remote })
}

let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + [UInt8](repeating: 7, count: 40))
let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0] + [UInt8](repeating: 7, count: 40))
private let publicResolver = FakeResolver(table: ["example.com": [IPAddress.parseLiteral("93.184.216.34")!],
                                                   "cdn.example.net": [IPAddress.parseLiteral("93.184.216.35")!]])
private struct Boom: Error {}

@Suite struct AssetDownloaderTests {
    private func make(sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) },
                      _ respond: @escaping @Sendable (URL) throws -> AssetHop) throws -> (AssetDownloader, ProjectAssetStore) {
        let (_, _, assets) = try makeAssetStore()
        return (AssetDownloader(fetcher: ScriptedFetcher(respond: respond), resolver: publicResolver, sleep: sleep), assets)
    }

    private func leftovers(_ assets: ProjectAssetStore) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: assets.tempDirectory.path)) ?? []
    }

    @Test func aMissingPeerAddressFailsTheDownloadAndLeavesNoFile() async throws {
        // The fetcher reports nil for an unreadable or unparseable peer too, so one case covers both.
        let (downloader, assets) = try make { _ in okHop([pngBytes], remote: nil) }
        let result = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: [])
        guard case .failed(let message) = result else { Issue.record("downloaded without a verified peer"); return }
        #expect(message.contains("example.com"))
        #expect(assets.list().isEmpty)
        #expect(leftovers(assets).isEmpty)
    }

    @Test func aPrivatePeerAddressStillFailsTheDownloadAndLeavesNoFile() async throws {
        let (downloader, assets) = try make { _ in okHop([pngBytes], remote: IPAddress.parseLiteral("10.0.0.5")) }
        let result = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: [])
        guard case .failed = result else { Issue.record("downloaded from a private peer"); return }
        #expect(assets.list().isEmpty)
        #expect(leftovers(assets).isEmpty)
    }

    @Test func successWritesTheExactBytesAndReportsTheHost() async throws {
        let (downloader, assets) = try make { _ in okHop([pngBytes.prefix(10), pngBytes.dropFirst(10)], length: pngBytes.count) }
        let result = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: [])
        #expect(result == .downloaded(name: "a.png", bytes: pngBytes.count, host: "example.com"))
        #expect(try assets.read(name: "a.png", limit: 1000) == pngBytes)
        #expect(leftovers(assets).isEmpty)
    }

    @Test func downloadAssetToPath() async throws {
        let (downloader, assets) = try make { _ in okHop([pngBytes], length: pngBytes.count) }
        let result = await downloader.download(url: "https://example.com/a.png", name: "Images/Icons/a.png", into: assets, swiftFiles: [],
                                               executableName: "App")
        #expect(result == .downloaded(name: "Images/Icons/a.png", bytes: pngBytes.count, host: "example.com"))
        #expect(try assets.read(name: "Images/Icons/a.png", limit: 1000) == pngBytes)
        #expect(leftovers(assets).isEmpty)
    }

    @Test func aReservedOrTraversingPathFailsBeforeAnyFetch() async throws {
        let (downloader, assets) = try make { _ in Issue.record("fetched"); return okHop([]) }
        for name in ["../a.png", "Frameworks/a.png", "App/a.png", "Foo.bundle/a.png", "a/b/c/d/e.png"] {
            guard case .failed = await downloader.download(url: "https://example.com/a.png", name: name, into: assets, swiftFiles: [],
                                                           executableName: "App") else { Issue.record("accepted \(name)"); continue }
        }
        #expect(assets.list().isEmpty && assets.folders().isEmpty)
    }

    @Test func aBadNameOrURLFailsBeforeAnyFetch() async throws {
        let (downloader, assets) = try make { _ in Issue.record("fetched"); return okHop([]) }
        for (url, name) in [("https://example.com/a.png", "a.exe"), ("not a url", "a.png"), ("http://example.com/a.png", "a.png"),
                            ("https://127.0.0.1/a.png", "a.png")] {
            guard case .failed = await downloader.download(url: url, name: name, into: assets, swiftFiles: []) else {
                Issue.record("accepted \(url) \(name)"); continue
            }
        }
    }

    @Test func aRedirectToAPrivateAddressIsRejectedAfterTheHop() async throws {
        let (downloader, assets) = try make { url in
            url.host == "example.com" ? .redirect(status: 302, location: "https://127.0.0.1/a.png") : okHop([pngBytes])
        }
        let result = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: [])
        #expect(result == .failed(AssetDownloadError.blockedHost("127.0.0.1").message))
        #expect(assets.list().isEmpty)
    }

    @Test func aRelativeRedirectIsResolvedAndFollowed() async throws {
        let (downloader, assets) = try make { url in
            url.path == "/a.png" ? .redirect(status: 301, location: "/real/b.png") : okHop([pngBytes])
        }
        let result = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: [])
        #expect(result == .downloaded(name: "a.png", bytes: pngBytes.count, host: "example.com"))
    }

    @Test func theHostReportedIsTheOneThatServedTheBytes() async throws {
        let (downloader, assets) = try make { url in
            url.host == "example.com" ? .redirect(status: 302, location: "https://cdn.example.net/x.png") : okHop([pngBytes])
        }
        let result = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: [])
        #expect(result == .downloaded(name: "a.png", bytes: pngBytes.count, host: "cdn.example.net"))
    }

    @Test func threeRedirectsAreFollowedAndAFourthIsRejected() async throws {
        let (downloader, assets) = try make { url in
            let n = Int(url.lastPathComponent) ?? 0
            return n < 3 ? .redirect(status: 302, location: "https://example.com/\(n + 1)") : okHop([pngBytes])
        }
        #expect(await downloader.download(url: "https://example.com/0", name: "a.png", into: assets, swiftFiles: [])
                == .downloaded(name: "a.png", bytes: pngBytes.count, host: "example.com"))
        let (limited, assets2) = try make { url in
            .redirect(status: 302, location: "https://example.com/\((Int(url.lastPathComponent) ?? 0) + 1)")
        }
        #expect(await limited.download(url: "https://example.com/0", name: "a.png", into: assets2, swiftFiles: [])
                == .failed(AssetDownloadError.tooManyRedirects.message))
    }

    @Test func aStreamPastTenMebibytesAbortsLeavingNothing() async throws {
        let chunk = Data(repeating: 1, count: 1 << 20)
        let (downloader, assets) = try make { _ in okHop([pngBytes] + Array(repeating: chunk, count: 10)) }
        let result = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: [])
        #expect(result == .failed("a.png is over 10 MB."))
        #expect(assets.list().isEmpty && leftovers(assets).isEmpty)
    }

    @Test func aProjectNearItsCapAbortsASmallerStreamAndLeavesNothingBehind() async throws {
        let (downloader, assets) = try make { _ in okHop(Array(repeating: Data(repeating: 1, count: 1 << 20), count: 6)) }
        for i in 0..<9 { try assets.write(name: "f\(i).txt", data: Data(count: 5 << 20)) }  // 45 MiB
        let before = assets.list()
        let result = await downloader.download(url: "https://example.com/a.json", name: "a.json", into: assets, swiftFiles: [])
        #expect(result == .failed("The project's assets would pass 50 MB."))
        #expect(assets.list() == before && leftovers(assets).isEmpty)
    }

    @Test func replacingAnAssetFreesItsBytesForTheCap() async throws {
        let (downloader, assets) = try make { _ in okHop(Array(repeating: Data(repeating: 1, count: 1 << 20), count: 6)) }
        for i in 0..<9 { try assets.write(name: "f\(i).txt", data: Data(count: 5 << 20)) }
        let result = await downloader.download(url: "https://example.com/a.json", name: "F0.TXT", into: assets, swiftFiles: [])
        #expect(result == .downloaded(name: "f0.txt", bytes: 6 << 20, host: "example.com"))
    }

    @Test func aDeclaredLengthOverTheLimitAbortsBeforeReading() async throws {
        let (downloader, assets) = try make { _ in
            // Were the body read, the one-byte stream would fail the PNG check instead of the size check.
            .body(status: 200, contentLength: 11 << 20, chunks: chunkStream([Data([1])]), remoteAddress: { nil })
        }
        let result = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: [])
        #expect(result == .failed("a.png is over 10 MB."))
        #expect(leftovers(assets).isEmpty)
    }

    @Test func aMagicByteMismatchIsAnErrorAndLeavesNoFile() async throws {
        let (downloader, assets) = try make { _ in okHop([pngBytes]) }
        let result = await downloader.download(url: "https://example.com/a.jpg", name: "photo.jpg", into: assets, swiftFiles: [])
        #expect(result == .failed("photo.jpg doesn't look like a JPEG."))
        #expect(assets.list().isEmpty && leftovers(assets).isEmpty)
    }

    @Test func aNon200StatusFails() async throws {
        let (downloader, assets) = try make { _ in .body(status: 404, contentLength: nil, chunks: chunkStream([Data("secret body".utf8)]), remoteAddress: { nil }) }
        let result = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: [])
        #expect(result == .failed(AssetDownloadError.httpStatus(404).message))
    }

    @Test func aFetcherThatThrowsMidwayLeavesNoFile() async throws {
        let (downloader, assets) = try make { _ in okHop([pngBytes], thenFail: Boom()) }
        guard case .failed = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: []) else {
            Issue.record("succeeded"); return
        }
        #expect(assets.list().isEmpty && leftovers(assets).isEmpty)
    }

    @Test func aFetcherThatThrowsBeforeTheBodyFails() async throws {
        let (downloader, assets) = try make { _ in throw Boom() }
        guard case .failed = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: []) else {
            Issue.record("succeeded"); return
        }
    }

    @Test func aTimeoutAgainstAHangingStreamLeavesNoFile() async throws {
        let (downloader, assets) = try make(sleep: { _ in }) { _ in okHop([pngBytes], hang: true) }
        let result = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: [])
        #expect(result == .failed(AssetDownloadError.timedOut.message))
        #expect(assets.list().isEmpty && leftovers(assets).isEmpty)
    }

    @Test func aBlockedRemoteAddressDiscardsTheDownload() async throws {
        let (downloader, assets) = try make { _ in okHop([pngBytes], remote: IPAddress.parseLiteral("192.168.1.9")) }
        let result = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: [])
        #expect(result == .failed(AssetDownloadError.blockedHost("example.com").message))
        #expect(assets.list().isEmpty && leftovers(assets).isEmpty)
    }

    @Test func aPublicRemoteAddressIsFine() async throws {
        let (downloader, assets) = try make { _ in okHop([pngBytes], remote: IPAddress.parseLiteral("93.184.216.34")) }
        guard case .downloaded = await downloader.download(url: "https://example.com/a.png", name: "a.png", into: assets, swiftFiles: []) else {
            Issue.record("failed"); return
        }
    }
}
