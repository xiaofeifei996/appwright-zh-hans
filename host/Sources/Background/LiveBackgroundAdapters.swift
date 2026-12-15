import ActivityKit
import AgentActivityModel
import BackgroundTasks
import EditRunKit
import Foundation
import UIKit
import UserNotifications

// The live side of the coordinator's ports (BackgroundPorts.swift). Each adapter swallows its own failures: a request
// never depends on a Live Activity, a notification or a continued-processing task.

/// Wraps the spike's `ContinuedProcessingHandle`, which uses `Int64` units, behind the coordinator's port.
@available(iOS 26.0, *)
@MainActor
final class ContinuedTaskAdapter: ContinuedTaskHandle {
    private let handle: ContinuedProcessingHandle
    init(_ handle: ContinuedProcessingHandle) { self.handle = handle }

    func setProgress(completed: Int, total: Int) { handle.setProgress(completed: Int64(completed), total: Int64(total)) }
    func update(title: String, subtitle: String) { handle.update(title: title, subtitle: subtitle) }
    func complete(success: Bool) { handle.complete(success: success) }
}

@available(iOS 26.0, *)
@MainActor
struct LiveContinuedProcessingScheduler: ContinuedProcessingScheduling {
    func submit(id: String, title: String, subtitle: String,
                onExpire: @escaping @MainActor () -> Void) async throws -> any ContinuedTaskHandle {
        let result = await ContinuedProcessingTaskRunner.submit(identifier: id, title: title, subtitle: subtitle,
                                                                recordExpiry: {}, onLaunch: {}, onExpire: onExpire)
        return ContinuedTaskAdapter(try result.get())
    }
}

/// Before iOS 26 there is no continued-processing task: every submission is refused, so a request runs as it did
/// before (it just can't keep going once the app leaves the foreground).
@MainActor
struct UnavailableContinuedProcessingScheduler: ContinuedProcessingScheduling {
    func submit(id: String, title: String, subtitle: String,
                onExpire: @escaping @MainActor () -> Void) async throws -> any ContinuedTaskHandle {
        throw BackgroundRefusal(stage: .submit, description: "continued processing needs iOS 26")
    }
}

/// Shows the request's Live Activity. The coordinator's coalescer already spaces updates, so each one is delivered
/// at once; the operations run one after another so a late update can't land after the end.
@MainActor
final class LiveActivityPresenter: AgentActivityPresenting {
    private let controller: LiveActivityController
    private var tail: Task<Void, Never>?

    init(controller: LiveActivityController? = nil) { self.controller = controller ?? LiveActivityController() }

    func start(_ attributes: AgentActivityAttributes, state: AgentActivityState) -> Bool {
        controller.start(attributes, state: state) == nil
    }

    /// Each operation takes its activity when it is called, not when it runs, so a request that starts while the
    /// previous one's end is still queued can't have its activity ended by it.
    func update(_ state: AgentActivityState) {
        let target = controller.current
        enqueue { await LiveActivityController.deliver(state, to: target) }
    }

    func end(_ state: AgentActivityState) {
        let target = controller.detach()
        enqueue { await LiveActivityController.finish(state, target) }
    }

    func flush() async { await tail?.value }

    private func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }
}

/// Local notifications for the moments that need the user. A tap carries the deep link in `userInfo`.
@MainActor
struct LiveNotifier: AgentNotifying {
    static let deepLinkKey = "deepLink"

    func requestAuthorization() {
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    func post(_ notification: AgentNotification) {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.threadIdentifier = notification.threadID
        content.sound = .default
        content.userInfo = [Self.deepLinkKey: notification.deepLink.absoluteString]
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        Task { try? await UNUserNotificationCenter.current().add(request) }
    }
}

/// Routes a tapped notification's deep link: an agent link to the agent router, a built app's `appwright://run/<id>`
/// (P-12) to the run-link router. Appwright's own notifications stay out of the foreground, where the policy never
/// posts them anyway; a built app's show as a banner.
///
/// Both callbacks are `@MainActor`. For an `async` delegate method the Objective-C thunk calls the system's completion
/// handler from whatever executor the method ran on; a nonisolated method ran on the cooperative pool, and UIKit
/// asserts when the response's completion handler (which snapshots the UI for state restoration) fires off the main
/// thread (s14 crash). Isolated to the main actor, the router call and the completion both happen on main.
final class AgentNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let open: @MainActor (URL) -> Void
    init(open: @escaping @MainActor (URL) -> Void) { self.open = open }

    /// Where a tapped notification's link goes: an agent link to the agent router, a run link (a built app's
    /// notification, P-12) to the run-link router. False when neither takes it.
    @MainActor
    static func route(_ url: URL, agent: AgentDeepLinkRouter, runLinks: RunLinkRouter) -> Bool {
        agent.handle(url) || runLinks.handle(url)
    }

    @MainActor
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let link = response.notification.request.content.userInfo[LiveNotifier.deepLinkKey] as? String
        guard let url = link.flatMap(URL.init(string:)) else { return }
        open(url)
    }

    /// A built app's notification (P-12) shows as a banner; Appwright's own stay hidden in the foreground.
    @MainActor
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let options = GuestNotificationPresentation.foreground(userInfo: notification.request.content.userInfo)
        var result: UNNotificationPresentationOptions = []
        if options.contains(.banner) { result.insert(.banner) }
        if options.contains(.list) { result.insert(.list) }
        if options.contains(.sound) { result.insert(.sound) }
        return result
    }
}

/// Background time from `beginBackgroundTask`. The system ends it by calling the expiration handler, which lets go.
@MainActor
struct UIKitBackgroundWork: BackgroundWorkAsserting {
    func begin(_ name: String) -> any BackgroundWorkAssertion { Assertion(name: name) }

    private final class Assertion: BackgroundWorkAssertion {
        private var identifier = UIBackgroundTaskIdentifier.invalid

        init(name: String) {
            identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
                MainActor.assumeIsolated { self?.end() }
            }
        }

        func end() {
            guard identifier != .invalid else { return }
            UIApplication.shared.endBackgroundTask(identifier)
            identifier = .invalid
        }
    }
}

/// The app's foreground state, read from UIKit.
@MainActor
struct UIKitLifecycle: AppLifecycleObserving {
    /// Inactive (the app switcher, Control Center) still counts as foreground; only the background doesn't.
    var isForeground: Bool { UIApplication.shared.applicationState != .background }
}

/// Removes its observers when it goes away.
final class LifecycleObservation: @unchecked Sendable {
    private let tokens: [any NSObjectProtocol]
    init(tokens: [any NSObjectProtocol]) { self.tokens = tokens }
    deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
}

/// Everything a chat session needs to run a request in the background. `live` is the app's; the e2e scenario swaps in
/// recording ports and a scripted lifecycle.
struct BackgroundServices {
    let scheduler: any ContinuedProcessingScheduling
    /// One per session: each owns its Live Activity.
    let makePresenter: @MainActor () -> any AgentActivityPresenting
    let notifier: any AgentNotifying
    let lifecycle: any AppLifecycleObserving
    /// Background time for work still owed when the app is leaving or the system ended the task.
    let work: any BackgroundWorkAsserting
    /// Calls `handler` each time the app enters the background or becomes active; the result keeps the observation alive.
    let observeLifecycle: @MainActor (_ handler: @escaping @MainActor () -> Void) -> AnyObject
    let defaults: UserDefaults
    let counter: AgentSubmissionCounter
    let now: () -> Date
    let schedule: ActivityUpdateCoalescer.Scheduler
    /// The request is waiting for the user to look at the project's agent sheet; and, later, it no longer is.
    let requestAgentSheet: @MainActor (UUID) -> Void
    let withdrawAgentSheet: @MainActor (UUID) -> Void

    @MainActor
    static func live(router: AgentDeepLinkRouter) -> BackgroundServices {
        let scheduler: any ContinuedProcessingScheduling
        if #available(iOS 26.0, *) { scheduler = LiveContinuedProcessingScheduler() } else {
            scheduler = UnavailableContinuedProcessingScheduler()
        }
        return BackgroundServices(
            scheduler: scheduler, makePresenter: { LiveActivityPresenter() }, notifier: LiveNotifier(),
            lifecycle: UIKitLifecycle(), work: UIKitBackgroundWork(), observeLifecycle: Self.observeUIKitLifecycle,
            defaults: .standard, counter: .shared, now: Date.init, schedule: Self.sleepingScheduler,
            requestAgentSheet: { router.requestSheet(for: $0) }, withdrawAgentSheet: { router.withdrawSheetRequest(for: $0) })
    }

    @MainActor
    private static func observeUIKitLifecycle(_ handler: @escaping @MainActor () -> Void) -> AnyObject {
        let center = NotificationCenter.default
        let tokens = [UIApplication.didEnterBackgroundNotification, UIApplication.didBecomeActiveNotification].map {
            center.addObserver(forName: $0, object: nil, queue: .main) { _ in MainActor.assumeIsolated(handler) }
        }
        return LifecycleObservation(tokens: tokens)
    }

    @MainActor
    static let sleepingScheduler: ActivityUpdateCoalescer.Scheduler = { delay, action in
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            if !Task.isCancelled { action() }
        }
        return { task.cancel() }
    }
}
