#if DEBUG
import EditRunKit
import Foundation

/// An `HTTPTransport` that answers each request with the next scripted response body, streamed in small chunks so the
/// real SSE parser and stream accumulators see fragments as they would on the wire. It records every request (URL,
/// headers and body) for the scenario's checks. No network. Simulator scenarios only.
final class ScriptedTransport: HTTPTransport, @unchecked Sendable {
    struct Recorded: Sendable {
        let url: String
        let headers: [String: String]
        let body: Data
    }

    private let lock = NSLock()
    private var bodies: [String]
    private var recorded: [Recorded] = []
    private let chunkSize: Int

    init(_ bodies: [String], chunkSize: Int = 23) {
        self.bodies = bodies
        self.chunkSize = chunkSize
    }

    var requests: [Recorded] { lock.withLock { recorded } }

    func send(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        let next: String? = lock.withLock {
            recorded.append(Recorded(url: request.url?.absoluteString ?? "", headers: request.allHTTPHeaderFields ?? [:],
                                     body: request.httpBody ?? Data()))
            return bodies.isEmpty ? nil : bodies.removeFirst()
        }
        let url = request.url ?? URL(string: "about:blank")!
        guard let next else {
            let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: [:])!
            return (response, AsyncThrowingStream { $0.yield(Data("script exhausted".utf8)); $0.finish() })
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["content-type": "text/event-stream"])!
        let data = Data(next.utf8), size = chunkSize
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            var offset = 0
            while offset < data.count {
                continuation.yield(data[offset..<min(offset + size, data.count)])
                offset += size
            }
            continuation.finish()
        }
        return (response, stream)
    }
}
#endif
