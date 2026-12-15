import Foundation

public protocol DocsCaching: Sendable {
    func get(_ path: String) -> DocsPage?
    func put(_ path: String, _ page: DocsPage)
}

/// Apple docs pages by path for a week, on the shared `FileTTLCache`.
public struct FileDocsCache: DocsCaching, @unchecked Sendable {
    public static let defaultTTL: TimeInterval = 7 * 24 * 3600

    private let cache: FileTTLCache<DocsPage>

    public init(directory: URL, clock: @escaping @Sendable () -> Date = { Date() }, ttl: TimeInterval = FileDocsCache.defaultTTL) {
        cache = FileTTLCache(directory: directory, ttl: ttl, clock: clock)
    }

    static func fileName(for path: String) -> String { FileTTLCache<DocsPage>.fileName(for: path) }

    public func get(_ path: String) -> DocsPage? { cache.get(path) }

    public func put(_ path: String, _ page: DocsPage) { cache.put(path, page) }
}
