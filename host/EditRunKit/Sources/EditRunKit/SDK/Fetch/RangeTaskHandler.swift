import Foundation

/// Per-task delegate: hands over the response, then buffers body pieces for a pull-based
/// reader. The task is suspended while more than `highWater` bytes wait unread, so a fast
/// network never queues a whole run in memory.
final class RangeTaskHandler: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let highWater = 4 << 20
    static let lowWater = 1 << 20

    private let origin: URL
    private let cookieScope: CookieScope
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var responseWaiter: CheckedContinuation<ResponseInfo, Error>?
    private var bodyWaiter: CheckedContinuation<Data?, Error>?
    private var pieces: [Data] = []
    private var head = 0
    private var buffered = 0
    private var suspended = false
    private var ended = false
    private var failure: Error?

    init(origin: URL, cookieScope: CookieScope) { self.origin = origin; self.cookieScope = cookieScope }

    func start(_ task: URLSessionDataTask) async throws -> ResponseInfo {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock(); self.task = task; responseWaiter = continuation; lock.unlock()
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    /// The next body piece, nil at the end; throws the transfer's error.
    func next() async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, Error>) in
                lock.lock()
                if let piece = popLocked() { lock.unlock(); continuation.resume(returning: piece); return }
                if ended {
                    let error = failure
                    lock.unlock()
                    if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: nil) }
                    return
                }
                bodyWaiter = continuation
                lock.unlock()
            }
        } onCancel: { [weak self] in self?.cancelTask() }
    }

    private func cancelTask() { lock.lock(); let task = task; lock.unlock(); task?.cancel() }

    private func popLocked() -> Data? {
        guard head < pieces.count else { return nil }
        let piece = pieces[head]
        head += 1
        if head > 64 { pieces.removeFirst(head); head = 0 }
        buffered -= piece.count
        if suspended, buffered < Self.lowWater { suspended = false; task?.resume() }
        return piece
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock(); let waiter = responseWaiter; responseWaiter = nil; lock.unlock()
        if let http = response as? HTTPURLResponse { waiter?.resume(returning: ResponseInfo(http)) } else {
            waiter?.resume(throwing: URLError(.badServerResponse))
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        if let waiter = bodyWaiter {
            bodyWaiter = nil
            lock.unlock()
            waiter.resume(returning: data)
            return
        }
        pieces.append(data)
        buffered += data.count
        if !suspended, buffered > Self.highWater { suspended = true; dataTask.suspend() }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let responseWaiter = self.responseWaiter
        self.responseWaiter = nil
        ended = true
        failure = error
        let bodyWaiter = self.bodyWaiter
        self.bodyWaiter = nil
        lock.unlock()
        responseWaiter?.resume(throwing: error ?? URLError(.badServerResponse))
        if let error { bodyWaiter?.resume(throwing: error) } else { bodyWaiter?.resume(returning: nil) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        var next = request
        for header in ["Range", "Cookie", "Accept-Encoding"] {
            next.setValue(task.originalRequest?.value(forHTTPHeaderField: header), forHTTPHeaderField: header)
        }
        return RedirectPolicy.follow(next, origin: origin, cookieScope: cookieScope)
    }
}
