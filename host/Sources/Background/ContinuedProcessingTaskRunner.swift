import BackgroundTasks
import EditRunKit
import Foundation
import os

/// Why a continued-processing submission didn't happen.
struct BackgroundRefusal: BackgroundTaskRefusal, CustomStringConvertible {
    enum Stage { case register, submit }
    let stage: Stage
    let detail: String
    var refusedRegistration: Bool { stage == .register }
    var description: String { "\(stage == .register ? "register" : "submit"): \(detail)" }
    init(stage: Stage, description: String) { self.stage = stage; self.detail = description }
}

/// One submitted `BGContinuedProcessingTask`. The system hands over the real task later, on its own queue; until
/// then `progress`/`update` are no-ops. Callbacks are fixed at creation, before the task is registered, so a
/// launch or expiry can't beat their assignment. Expiry is handled on the system's queue first (log + complete),
/// then reported on the main actor.
@available(iOS 26.0, *)
@MainActor
final class ContinuedProcessingHandle {
    let identifier: String
    private(set) var task: BGContinuedProcessingTask?
    private(set) var launchedAt: Date?
    private(set) var expiredAt: Date?
    private(set) var completedAt: Date?
    private let onLaunch: @MainActor () -> Void
    private let onExpire: @MainActor () -> Void
    /// Decides who calls `setTaskCompleted`, once: expiry, `complete`, or `attach` when `complete` came first.
    private let latch = ContinuedTaskLatch()
    private let recordExpiry: @Sendable () -> Void

    fileprivate init(identifier: String, recordExpiry: @escaping @Sendable () -> Void,
                     onLaunch: @escaping @MainActor () -> Void, onExpire: @escaping @MainActor () -> Void) {
        self.identifier = identifier; self.recordExpiry = recordExpiry; self.onLaunch = onLaunch; self.onExpire = onExpire
    }

    fileprivate func attach(_ task: BGContinuedProcessingTask) {
        self.task = task
        launchedAt = Date()
        // Completion was asked for before the system handed the task over: finish it now, or it would run forever.
        if let success = latch.attach() { task.setTaskCompleted(success: success) }
        onLaunch()
    }

    /// Runs on the system's queue as soon as the system expires the task.
    fileprivate nonisolated func expire(_ task: BGContinuedProcessingTask) {
        recordExpiry()
        if latch.expire() { task.setTaskCompleted(success: false) }
        Task { @MainActor in
            self.expiredAt = Date()
            self.onExpire()
        }
    }

    /// `total` < 0 makes the progress indeterminate.
    func setProgress(completed: Int64, total: Int64) {
        guard let progress = task?.progress else { return }
        progress.totalUnitCount = total
        progress.completedUnitCount = completed
    }

    func update(title: String, subtitle: String) { task?.updateTitle(title, subtitle: subtitle) }

    func complete(success: Bool) {
        guard completedAt == nil else { return }
        completedAt = Date()
        if let finishNow = latch.complete(success: success) { task?.setTaskCompleted(success: finishNow) }
    }
}

@available(iOS 26.0, *)
enum ContinuedProcessingTaskRunner {
    /// A child of the running bundle id (a re-signed install gets a different one); it must match a
    /// `BGTaskSchedulerPermittedIdentifiers` wildcard, which project.yml emits for the build id and the owner's team id
    /// (another team's re-signed install isn't listed, so `register` returns false there).
    static var identifierPrefix: String { BackgroundIdentifiers.prefix(bundleID: Bundle.main.bundleIdentifier) }

    /// `<prefix><project id>.<n>`, registered right before it is submitted (one handler per exact identifier;
    /// registering twice in one process kills the app).
    static func identifier(projectID: String, submission: Int) -> String {
        "\(identifierPrefix)\(projectID).\(submission)"
    }

    /// Registers the exact identifier, then submits with `.fail`: a refusal comes back at once.
    @MainActor
    static func submit(identifier: String, title: String, subtitle: String,
                       recordExpiry: @escaping @Sendable () -> Void,
                       onLaunch: @escaping @MainActor () -> Void,
                       onExpire: @escaping @MainActor () -> Void) async -> Result<ContinuedProcessingHandle, BackgroundRefusal> {
        let handle = ContinuedProcessingHandle(identifier: identifier, recordExpiry: recordExpiry, onLaunch: onLaunch, onExpire: onExpire)
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let task = task as? BGContinuedProcessingTask else { return }
            nonisolated(unsafe) let box = task
            box.expirationHandler = { handle.expire(box) }
            Task { @MainActor in handle.attach(box) }
        }
        guard registered else {
            return .failure(BackgroundRefusal(stage: .register, description: "register returned false (identifier not permitted)"))
        }
        let outcome: String? = await Task.detached {
            let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
            request.strategy = .fail
            do { try BGTaskScheduler.shared.submit(request); return nil } catch {
                let ns = error as NSError
                return "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
            }
        }.value
        if let outcome { return .failure(BackgroundRefusal(stage: .submit, description: outcome)) }
        return .success(handle)
    }
}
