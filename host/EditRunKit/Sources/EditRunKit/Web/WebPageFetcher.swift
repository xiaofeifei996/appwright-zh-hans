import Foundation

public enum PageKind: String, Codable, Equatable, Sendable { case html, text, markdown, json }

/// One fetched page: decoded text, the URL that finally answered, and the raw body size.
public struct FetchedPage: Equatable, Sendable {
    public let finalURL: URL
    public let kind: PageKind
    public let text: String
    public let bytes: Int

    public init(finalURL: URL, kind: PageKind, text: String, bytes: Int) {
        self.finalURL = finalURL; self.kind = kind; self.text = text; self.bytes = bytes
    }
}

public protocol WebPageFetching: Sendable {
    func fetch(_ url: URL) async -> Result<FetchedPage, WebReadError>
}

/// The read_page fetch policy: the download URL guard on every hop, at most 3 redirects, a 2 MB streaming cap, a 15 s
/// timeout, a post-body peer check that fails closed, and an allow-list of text content types.
public struct WebPageFetcher: WebPageFetching {
    public static let maxBytes = 2 * 1024 * 1024
    public static let maxRedirects = 3
    public static let timeout: Duration = .seconds(15)
    public static let acceptHeader = "text/html, text/markdown, text/plain, application/json;q=0.9, */*;q=0.1"

    private let fetcher: any AssetFetching
    private let resolver: any HostResolving
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(fetcher: any AssetFetching, resolver: any HostResolving,
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.fetcher = fetcher; self.resolver = resolver; self.sleep = sleep
    }

    public func fetch(_ url: URL) async -> Result<FetchedPage, WebReadError> {
        enum Raced { case finished(Result<FetchedPage, WebReadError>), timedOut }
        return await withTaskGroup(of: Raced.self) { group in
            group.addTask { .finished(await self.load(url)) }
            group.addTask {
                do { try await self.sleep(Self.timeout) } catch {}
                return .timedOut
            }
            let first = await group.next()
            group.cancelAll()
            while await group.next() != nil {}
            if case .finished(let result) = first { return result }
            return .failure(.timedOut)
        }
    }

    private func load(_ start: URL) async -> Result<FetchedPage, WebReadError> {
        do {
            let (hopURL, hop) = try await GuardedHops.follow(start, maxBytes: Self.maxBytes, fetcher: fetcher, resolver: resolver, maxRedirects: Self.maxRedirects)
            guard case .body(let status, let contentLength, let contentType, let chunks, let remoteAddress) = hop else {
                return .failure(.badRedirect)
            }
            guard status == 200 else { return .failure(.httpStatus(status)) }
            if let contentLength, contentLength > Self.maxBytes { return .failure(.tooLarge) }
            let declared = PageContentType(header: contentType)
            if let declared, declared.kind == nil { return .failure(.unsupportedType(declared.mime)) }

            var body = Data()
            for try await chunk in chunks {
                body.append(chunk)
                if body.count > Self.maxBytes { return .failure(.tooLarge) }
            }
            // A cancelled stream ends quietly; without this check a timed-out read would be returned as a page.
            try Task.checkCancellation()
            let host = hopURL.host ?? ""
            guard let address = remoteAddress() else { return .failure(.unverifiedPeer(host)) }
            if address.isBlocked { return .failure(.blockedHost(host)) }

            let kind: PageKind
            if let declared, let known = declared.kind {
                kind = known
            } else if Self.looksLikeHTML(body) {
                kind = .html
            } else {
                return .failure(.unsupportedType("an unknown type"))
            }
            let text = TextDecoding.decode(body, declaredCharset: declared?.charset, sniffMeta: kind == .html)
            return .success(FetchedPage(finalURL: hopURL, kind: kind, text: text, bytes: body.count))
        } catch let error as AssetDownloadError {
            return .failure(WebReadError(error))
        } catch is CancellationError {
            return .failure(.transport("cancelled"))
        } catch {
            return .failure(.transport(error.localizedDescription))
        }
    }

    private static func looksLikeHTML(_ body: Data) -> Bool {
        let head = String(decoding: body.prefix(256), as: UTF8.self).drop { $0.isWhitespace }.lowercased()
        return head.hasPrefix("<!doctype") || head.hasPrefix("<html")
    }
}

/// A parsed Content-Type header.
struct PageContentType {
    let mime: String
    let charset: String?

    init?(header: String?) {
        guard let header else { return nil }
        // Keep empty parts: ";charset=utf-8" has no media type, and must not read its charset as one.
        let parts = header.split(separator: ";", omittingEmptySubsequences: false)
        guard let first = parts.first else { return nil }
        let mime = first.trimmingCharacters(in: .whitespaces).lowercased()
        guard !mime.isEmpty else { return nil }
        self.mime = mime
        charset = parts.dropFirst().lazy.compactMap { part -> String? in
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, pair[0].lowercased() == "charset" else { return nil }
            return pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }.first
    }

    var kind: PageKind? {
        switch mime {
        case "text/html": .html
        case "text/plain": .text
        case "text/markdown": .markdown
        case "application/json": .json
        default: nil
        }
    }
}

enum TextDecoding {
    /// Header charset first, then a `<meta charset>` in the first KB of HTML, then lossy UTF-8.
    static func decode(_ data: Data, declaredCharset: String?, sniffMeta: Bool) -> String {
        if let name = declaredCharset ?? (sniffMeta ? metaCharset(in: data) : nil),
           let encoding = encoding(named: name), let text = String(data: data, encoding: encoding) {
            return text
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func encoding(named name: String) -> String.Encoding? {
        let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
    }

    private static func metaCharset(in data: Data) -> String? {
        let head = String(decoding: data.prefix(1024).map { $0 < 0x80 ? $0 : 0x20 }, as: UTF8.self)
        let pattern = #"<meta[^>]+charset\s*=\s*["']?([A-Za-z0-9_\-:.]+)"#
        guard let range = head.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let match = String(head[range])
        guard let equals = match.range(of: "charset", options: .caseInsensitive) else { return nil }
        return String(match[equals.upperBound...].drop { $0 == " " || $0 == "=" || $0 == "\"" || $0 == "'" })
    }
}
