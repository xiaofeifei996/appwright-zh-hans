import Foundation

/// The network seam: tests inject a fake, the app uses `URLSessionTransport`.
public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>)
}

/// `URLSession`-backed transport. Bytes are forwarded at the end of every line, or every 4 KB if a line
/// is longer, so streamed events reach the parser as they arrive rather than waiting for a full buffer.
public struct URLSessionTransport: HTTPTransport {
    static let maxChunk = 4096
    let session: URLSession

    /// A private session: requests carry the API key, so nothing may be written to the shared URL cache, cookie
    /// jar or credential store (an on-disk `Cache.db` would hold the request headers, key included).
    public static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        // Not waitsForConnectivity: offline it hangs for the 7-day resource timeout with no URLError, so the retry
        // budget and the network pause (which count on the error) would never run.
        return configuration
    }

    /// A session that never follows a redirect: a 3xx comes back as the response. For requests whose headers carry a
    /// secret, so a redirect can't forward them to another origin.
    public static func makeNonRedirectingSession(configuration: URLSessionConfiguration = makeConfiguration()) -> URLSession {
        URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
    }

    private final class RefuseRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    public init(session: URLSession = URLSession(configuration: URLSessionTransport.makeConfiguration())) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, Error>) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw AgentError.invalidResponse("non-HTTP response") }
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            let pump = Task {
                do {
                    var buffer = Data()
                    for try await byte in bytes {
                        buffer.append(byte)
                        if byte == 0x0A || buffer.count >= Self.maxChunk {
                            continuation.yield(buffer)
                            buffer.removeAll(keepingCapacity: true)
                        }
                    }
                    if !buffer.isEmpty { continuation.yield(buffer) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in pump.cancel() }
        }
        return (http, stream)
    }
}
