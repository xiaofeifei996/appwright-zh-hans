#if DEBUG
import EditRunKit
import Foundation

/// Launch mode `-docs-probe`: real keyless GETs to developer.apple.com through the app's own fetcher, converter and
/// cache. No Claude call, no key. Fetches SwiftUI Button, the HIG's Buttons page, then Button again (a cache hit),
/// and writes `Documents/docs-probe.json`. Only sizes and titles are written, never page text (Apple's text is not ours
/// to keep). Run it with scripts/sim-docs-probe.sh.
@MainActor
enum DocsProbe {
    static let flag = "-docs-probe"
    static let fileName = "docs-probe.json"

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let entries: [DocsProbeEntry]
    }

    static func start(documents: URL) {
        Task { await run(documents: documents) }
    }

    private static func run(documents: URL) async {
        let cacheDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("docs-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: cacheDirectory) }
        let cache = FileDocsCache(directory: cacheDirectory)
        let lookup = AppleDocsLookup(fetcher: URLSessionDocsFetcher(), cache: cache)

        var entries: [DocsProbeEntry] = []
        var failures: [String] = []
        for path in DocsProbeVerdict.paths {
            let wasCached = cache.get(path) != nil
            do {
                switch try await lookup.lookup(path) {
                case .page(let page): entries.append(DocsProbeVerdict.entry(path: path, page: page, cacheHit: wasCached))
                case .error(let message): failures.append(message)
                }
            } catch {
                failures.append("\(path): \(error)")
            }
        }
        var verdict = DocsProbeVerdict.evaluate(entries)
        if !failures.isEmpty { verdict = (false, failures + verdict.reasons) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let result = Result(pass: verdict.pass, reasons: verdict.reasons, entries: entries)
        if let data = try? encoder.encode(result) {
            try? data.write(to: documents.appendingPathComponent(fileName), options: .atomic)
        }
    }
}
#endif
