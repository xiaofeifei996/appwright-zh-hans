#if DEBUG
import EditRunKit
import Foundation

/// Launch mode `-assets-probe`: one real download of a pinned public-domain picture (Wikimedia Commons, CC0, 269
/// bytes) through the app's own downloader, `URLSessionAssetFetcher` and `SystemHostResolver`, then two local URLs
/// that must be refused before any connection. No Claude call, no key. Writes `Documents/assets-probe.json`: sizes,
/// timings and refusal messages, never the picture. Run it with scripts/sim-assets-probe.sh.
@MainActor
enum AssetsProbe {
    static let flag = "-assets-probe"
    static let fileName = "assets-probe.json"
    static let assetName = "probe.png"

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let entries: [AssetsProbeEntry]
    }

    static func start(documents: URL) {
        Task { await run(documents: documents) }
    }

    private static func run(documents: URL) async {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("assets-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let store = ProjectAssetStore(directory: scratch.appendingPathComponent(ProjectAssetStore.folderName),
                                      tempDirectory: scratch.appendingPathComponent(ProjectAssetStore.tempFolderName))
        let fetcher = CountingFetcher(inner: URLSessionAssetFetcher())
        let downloader = AssetDownloader(fetcher: fetcher, resolver: SystemHostResolver())

        var entries: [AssetsProbeEntry] = []
        for url in AssetsProbeVerdict.urls {
            let before = fetcher.count
            let start = ContinuousClock.now
            let result = await downloader.download(url: url, name: assetName, into: store, swiftFiles: [])
            let elapsed = start.duration(to: .now)
            let milliseconds = Int(elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
            switch result {
            case .downloaded(_, let bytes, _):
                entries.append(AssetsProbeEntry(url: url, downloaded: true, bytes: bytes, connections: fetcher.count - before,
                                                elapsedMilliseconds: milliseconds, detail: nil))
            case .failed(let message):
                entries.append(AssetsProbeEntry(url: url, downloaded: false, bytes: 0, connections: fetcher.count - before,
                                                elapsedMilliseconds: milliseconds, detail: message))
            }
        }
        let verdict = AssetsProbeVerdict.evaluate(entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let result = Result(pass: verdict.pass, reasons: verdict.reasons, entries: entries)
        if let data = try? encoder.encode(result) {
            try? data.write(to: documents.appendingPathComponent(fileName), options: .atomic)
        }
    }
}

/// Counts the requests that reach the network, so a refused URL can be shown to have made none.
private final class CountingFetcher: AssetFetching, @unchecked Sendable {
    private let inner: any AssetFetching
    private let lock = NSLock()
    private var requests = 0
    init(inner: any AssetFetching) { self.inner = inner }
    var count: Int { lock.withLock { requests } }

    func get(_ url: URL) async throws -> AssetHop {
        lock.withLock { requests += 1 }
        return try await inner.get(url)
    }

    // Forwarded, so the inner fetcher's streaming cap and per-request headers still apply.
    func get(_ url: URL, maxBytes: Int) async throws -> AssetHop {
        lock.withLock { requests += 1 }
        return try await inner.get(url, maxBytes: maxBytes)
    }

    func get(_ url: URL, maxBytes: Int, headers: [String: String]) async throws -> AssetHop {
        lock.withLock { requests += 1 }
        return try await inner.get(url, maxBytes: maxBytes, headers: headers)
    }
}
#endif
