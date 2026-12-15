import Foundation

/// How a failed run is retried: one delay per retry, slept through an injected function so
/// tests don't wait.
public struct RetryPolicy: Sendable {
    public let delays: [Duration]
    let sleep: @Sendable (Duration) async throws -> Void

    public init(delays: [Duration] = Self.standardDelays, sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.delays = delays
        self.sleep = sleep
    }

    public static let standardDelays: [Duration] = [.seconds(1), .seconds(4), .seconds(16)]
    public static let standard = RetryPolicy()
}

/// Download tuning that differs by platform.
public struct SDKDownloadConfig: Sendable {
    /// Runs fetched and decoded at once.
    public let concurrency: Int
    /// The most bytes one HTTP request asks for; a longer run is fetched in consecutive
    /// ranges. URLSession buffers ahead of the decoder regardless of `suspend()`, so this is
    /// what bounds the memory a run holds.
    public let window: Int
    public let retry: RetryPolicy

    public init(concurrency: Int, window: Int = .max, retry: RetryPolicy = .standard) {
        self.concurrency = concurrency
        self.window = window
        self.retry = retry
    }

    /// iPhone: two runs at once, 8 MB per request (measured in scripts/sdk-e2e.sh).
    public static let device = SDKDownloadConfig(concurrency: 2, window: 8 << 20)
    /// Mac: four runs, one request per run.
    public static let mac = SDKDownloadConfig(concurrency: 4)

    public static var platformDefault: SDKDownloadConfig {
        #if os(iOS)
        device
        #else
        mac
        #endif
    }
}
