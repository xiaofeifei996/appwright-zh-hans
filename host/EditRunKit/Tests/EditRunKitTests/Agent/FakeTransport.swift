import Foundation
@testable import EditRunKit

/// Scripted `HTTPTransport`: each `send` pops the next response and records the request.
final class FakeTransport: HTTPTransport, @unchecked Sendable {
    enum Reply {
        case response(status: Int, headers: [String: String] = [:], chunks: [Data], endsWith: (any Error)? = nil)
        case failure(any Error)
    }

    private let lock = NSLock()
    private var replies: [Reply]
    private var sent: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return sent }

    func send(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        let reply: Reply = {
            lock.lock(); defer { lock.unlock() }
            sent.append(request)
            return replies.isEmpty ? .failure(URLError(.badServerResponse)) : replies.removeFirst()
        }()
        switch reply {
        case .failure(let error):
            throw error
        case .response(let status, let headers, let chunks, let endsWith):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            let stream = AsyncThrowingStream<Data, Error> { continuation in
                for chunk in chunks { continuation.yield(chunk) }
                continuation.finish(throwing: endsWith)
            }
            return (response, stream)
        }
    }

    static func ok(fixture: Data, chunkSize: Int = 7) -> Reply {
        let chunks = stride(from: 0, to: fixture.count, by: chunkSize).map {
            Data(fixture[$0..<min($0 + chunkSize, fixture.count)])
        }
        return .response(status: 200, chunks: chunks)
    }

    static func status(_ code: Int, body: String = "", headers: [String: String] = [:]) -> Reply {
        .response(status: code, headers: headers, chunks: [Data(body.utf8)])
    }
}
