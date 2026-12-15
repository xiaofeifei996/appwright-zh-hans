import Foundation

/// Produces a short title for a chat. The host backs it with Apple's on-device model where there is one; it never
/// reaches the Claude API.
public protocol ChatTitling: Sendable {
    func title(prompt: String, summary: String) async throws -> String
}

/// Asks the model for a title and falls back to the first prompt's opening line on any failure, a timeout, a missing
/// model or output with nothing usable in it. Never throws.
public struct ChatTitleGenerator: Sendable {
    private let model: (any ChatTitling)?
    private let timeout: Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(model: (any ChatTitling)?, timeout: Duration = .seconds(10),
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.model = model; self.timeout = timeout; self.sleep = sleep
    }

    public func title(prompt: String, summary: String) async -> (String, TitleSource) {
        let fallback = (ChatTitle.fallback(prompt: prompt), TitleSource.prompt)
        guard let model else { return fallback }
        let raw = await Self.race(timeout: timeout, sleep: sleep) { try await model.title(prompt: prompt, summary: summary) }
        guard let raw, let cleaned = ChatTitle.sanitize(modelOutput: raw) else { return fallback }
        return (cleaned, .model)
    }

    /// The first of `work` and the timer to finish. A model that ignores cancellation can't hold the caller up, so
    /// this isn't a task group (a group waits for every child).
    private static func race(timeout: Duration, sleep: @escaping @Sendable (Duration) async throws -> Void,
                             _ work: @escaping @Sendable () async throws -> String) async -> String? {
        let race = Race()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                race.install(continuation)
                race.add(Task { race.finish(try? await work()) })
                race.add(Task { try? await sleep(timeout); race.finish(nil) })
            }
        } onCancel: { race.finish(nil) }
    }

    private final class Race: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String?, Never>?
        private var tasks: [Task<Void, Never>] = []
        private var outcome: String??

        func install(_ continuation: CheckedContinuation<String?, Never>) {
            lock.lock()
            if let outcome { lock.unlock(); continuation.resume(returning: outcome); return }
            self.continuation = continuation
            lock.unlock()
        }

        func add(_ task: Task<Void, Never>) {
            lock.lock()
            let done = outcome != nil
            if !done { tasks.append(task) }
            lock.unlock()
            if done { task.cancel() }
        }

        func finish(_ value: String?) {
            lock.lock()
            guard outcome == nil else { lock.unlock(); return }
            outcome = .some(value)
            let waiting = continuation
            continuation = nil
            let pending = tasks
            tasks = []
            lock.unlock()
            pending.forEach { $0.cancel() }
            waiting?.resume(returning: value)
        }
    }
}
