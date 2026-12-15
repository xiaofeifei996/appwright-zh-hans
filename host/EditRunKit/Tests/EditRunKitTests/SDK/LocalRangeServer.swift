import Foundation
@testable import EditRunKit

/// URLProtocol stub that serves a byte blob with Range support, for `https://<host>/…` where
/// `host` was registered. Each test registers its own host, so tests can run in parallel.
/// Scripted faults apply to the request numbers listed (all requests when `onRequests` is nil).
final class LocalRangeServer: URLProtocol, @unchecked Sendable {
    enum Fault: Sendable {
        case status(Int)
        case redirect(String)
        case ignoreRange
        case html
        case dropAfter(Int)
    }

    struct Request: Sendable {
        let range: String?
        let cookie: String?
        let acceptEncoding: String?
    }

    private final class State: @unchecked Sendable {
        let data: Data
        let fault: Fault?
        let onRequests: Set<Int>?
        var requests: [Request] = []
        init(data: Data, fault: Fault?, onRequests: Set<Int>?) { self.data = data; self.fault = fault; self.onRequests = onRequests }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var hosts: [String: State] = [:]

    /// Registers a fresh host serving `data`; returns its URL.
    static func serve(_ data: Data, fault: Fault? = nil, onRequests: Set<Int>? = nil) -> URL {
        let host = "range-\(UUID().uuidString.lowercased()).test"
        lock.lock(); hosts[host] = State(data: data, fault: fault, onRequests: onRequests); lock.unlock()
        return URL(string: "https://\(host)/Developer_Tools/Xcode.xip")!
    }

    static func requests(for url: URL) -> [Request] {
        lock.lock(); defer { lock.unlock() }
        return hosts[url.host!]?.requests ?? []
    }

    static func configure(_ config: URLSessionConfiguration) { config.protocolClasses = [LocalRangeServer.self] }

    override class func canInit(with request: URLRequest) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return request.url?.host.map { hosts[$0] != nil } ?? false
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let range = request.value(forHTTPHeaderField: "Range")
        Self.lock.lock()
        let state = Self.hosts[url.host!]!
        state.requests.append(Request(range: range, cookie: request.value(forHTTPHeaderField: "Cookie"),
                                      acceptEncoding: request.value(forHTTPHeaderField: "Accept-Encoding")))
        let number = state.requests.count
        Self.lock.unlock()
        let fault = state.onRequests.map { $0.contains(number) } ?? true ? state.fault : nil
        respond(state.data, range: range, fault: fault)
    }

    private func respond(_ data: Data, range: String?, fault: Fault?) {
        let url = request.url!
        switch fault {
        case .status(let code):
            finish(HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: [:])!, body: Data())
        case .redirect(let location):
            finish(HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                   headerFields: ["Location": location, "Set-Cookie": "leak=1"])!, body: Data())
        case .html:
            finish(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/html"])!,
                   body: Data("<html>sign in</html>".utf8))
        case .ignoreRange:
            finish(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Length": "\(data.count)"])!, body: data)
        case .dropAfter, nil:
            guard let range, let (lo, hi) = Self.parse(range, count: data.count) else {
                finish(HTTPURLResponse(url: url, statusCode: 416, httpVersion: "HTTP/1.1", headerFields: [:])!, body: Data()); return
            }
            let body = data.subdata(in: lo..<(hi + 1))
            let response = HTTPURLResponse(url: url, statusCode: 206, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Range": "bytes \(lo)-\(hi)/\(data.count)", "Content-Length": "\(body.count)",
                "Content-Type": "application/octet-stream"])!
            if case .dropAfter(let n) = fault {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body.prefix(n))
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
                return
            }
            finish(response, body: body)
        }
    }

    private func finish(_ response: HTTPURLResponse, body: Data) {
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // Deliver in pieces, like a network would.
        var pos = 0
        while pos < body.count {
            let end = min(pos + 4096, body.count)
            client?.urlProtocol(self, didLoad: body.subdata(in: pos..<end)); pos = end
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    static func parse(_ header: String, count: Int) -> (Int, Int)? {
        guard header.hasPrefix("bytes=") else { return nil }
        let parts = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let lo = Int(parts[0]), let hi = Int(parts[1]), lo <= hi, lo < count else { return nil }
        return (lo, min(hi, count - 1))
    }
}
