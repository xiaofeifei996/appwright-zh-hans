import Foundation

public protocol WebPageCaching: Sendable {
    /// The cached page for a URL, whether it is the page's final URL or one that redirected to it.
    func get(_ url: String) -> PageDocument?
    func put(requested: String, document: PageDocument)
}

/// Extracted pages by final URL (fragment stripped) for 24 hours, plus a short-lived alias from the URL the agent asked
/// for to the final one so a repeat read of a redirecting URL needs no fetch.
public struct FileWebPageCache: WebPageCaching {
    public static let ttl: TimeInterval = 24 * 3600

    struct Stored: Codable, Sendable {
        var document: PageDocument?
        var alias: String?
    }

    private let cache: FileTTLCache<Stored>

    public init(directory: URL, clock: @escaping @Sendable () -> Date = { Date() }) {
        cache = FileTTLCache(directory: directory, ttl: Self.ttl, clock: clock)
    }

    public static func key(_ url: String) -> String {
        guard var components = URLComponents(string: url) else { return url }
        components.fragment = nil
        return components.string ?? url
    }

    public func get(_ url: String) -> PageDocument? {
        guard let stored = cache.get(Self.key(url)) else { return nil }
        if let document = stored.document { return document }
        guard let alias = stored.alias else { return nil }
        return cache.get(alias)?.document
    }

    public func put(requested: String, document: PageDocument) {
        let final = Self.key(document.finalURL)
        cache.put(final, Stored(document: document, alias: nil))
        let asked = Self.key(requested)
        if asked != final { cache.put(asked, Stored(document: nil, alias: final)) }
    }
}
