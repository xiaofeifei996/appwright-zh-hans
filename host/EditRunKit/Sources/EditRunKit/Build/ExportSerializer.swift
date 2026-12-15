import Foundation

/// Runs export jobs one at a time, in submission order, app-wide. Two exports at once would share the exports folder
/// and the archive being written, so a second request (a sheet reopened after a dismissal, say) waits for the first.
/// A job cancelled while it waits never runs; a running job sees the cancellation through `Task.checkCancellation()`.
public actor ExportSerializer {
    private var tail: Task<Void, Never> = Task {}

    public init() {}

    /// Runs `work` after every earlier job has finished. `work` is blocking (it zips a bundle), so it runs in its own
    /// task, off the caller's actor.
    public func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        // No suspension point between reading and replacing `tail`, so concurrent callers queue in call order.
        let previous = tail
        let job = Task<T, Error> {
            await previous.value
            try Task.checkCancellation()
            return try work()
        }
        tail = Task { _ = await job.result }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }
}
