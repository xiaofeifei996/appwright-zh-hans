import Foundation
import AgentActivityModel

/// The system's continued-processing task for one submission. Calling `complete` after the system expired the task
/// is the adapter's to ignore.
@MainActor
public protocol ContinuedTaskHandle: AnyObject {
    /// `total < 0` means indeterminate.
    func setProgress(completed: Int, total: Int)
    func update(title: String, subtitle: String)
    func complete(success: Bool)
}

/// A scheduler's refusal that says whether the system refused to register the task identifier. That happens when the
/// install's Info.plist doesn't permit it (a store that suffixes the bundle ID without rewriting
/// `BGTaskSchedulerPermittedIdentifiers`), so it won't change until the app is reinstalled.
public protocol BackgroundTaskRefusal: Error {
    var refusedRegistration: Bool { get }
}

/// Whether requests can keep running in the background, as far as the coordinator has found out.
public enum BackgroundAvailability: Equatable, Sendable {
    /// No task has been submitted yet, or the last refusal wasn't this install's fault.
    case unknown
    case available
    /// The system refused to register the task identifier: the agent only runs while the app is open.
    case registrationRefused
}

/// The chat's note for an install whose background runs can't work.
public enum AgentBackgroundNote {
    public static func text(for availability: BackgroundAvailability) -> String? {
        guard availability == .registrationRefused else { return nil }
        return "Background runs aren't available with this install. Keep Appwright open while the agent works."
    }
}

/// Submits continued-processing tasks. The real one registers `id` right before it submits, once per identifier, and
/// refuses at once (by throwing) when the system won't run the task.
@MainActor
public protocol ContinuedProcessingScheduling {
    /// `onExpire` runs on the main actor when the system ends the task early, whether it ran out of budget or the user
    /// stopped it from the system's own UI.
    func submit(id: String, title: String, subtitle: String,
                onExpire: @escaping @MainActor () -> Void) async throws -> any ContinuedTaskHandle
}

/// Shows the request's Live Activity. Every failure is the adapter's to swallow: the request never depends on it.
@MainActor
public protocol AgentActivityPresenting {
    /// False when Live Activities are off or the start failed; the coordinator then sends no updates.
    func start(_ attributes: AgentActivityAttributes, state: AgentActivityState) -> Bool
    func update(_ state: AgentActivityState)
    func end(_ state: AgentActivityState)
    /// Returns once every update and end handed over so far has been delivered to the system. The coordinator waits
    /// for it before it lets go of the app's background time.
    func flush() async
}

extension AgentActivityPresenting {
    public func flush() async {}
}

/// Keeps the process running for a moment after the app left the foreground, so work that is still owed (posting a
/// notification, updating or ending the activity) can finish. The live one wraps `beginBackgroundTask`.
@MainActor
public protocol BackgroundWorkAsserting {
    func begin(_ name: String) -> any BackgroundWorkAssertion
}

@MainActor
public protocol BackgroundWorkAssertion: AnyObject {
    /// Safe to call twice.
    func end()
}

/// For where there is no background time to hold (tests, screenshots).
@MainActor
public struct NoBackgroundWork: BackgroundWorkAsserting {
    public nonisolated init() {}
    public func begin(_ name: String) -> any BackgroundWorkAssertion { Held() }
    private final class Held: BackgroundWorkAssertion { func end() {} }
}

@MainActor
public protocol AgentNotifying {
    /// Asks the system for notification permission. The coordinator calls it once, ever.
    func requestAuthorization()
    func post(_ notification: AgentNotification)
}

@MainActor
public protocol AppLifecycleObserving {
    var isForeground: Bool { get }
}
