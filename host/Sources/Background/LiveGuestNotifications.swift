import EditRunKit
import Foundation
import UserNotifications

/// Guest notifications (P-12) on Appwright's own `UNUserNotificationCenter`: a `GuestNotificationPlan` becomes a
/// request with a time-interval or calendar trigger, under Appwright's permission.
@MainActor
final class LiveGuestNotificationCenter: GuestNotificationCenter {
    private var center: UNUserNotificationCenter { .current() }

    func authorizationStatus() async -> GuestAuthorizationStatus {
        Self.status(await center.notificationSettings().authorizationStatus)
    }

    func requestAuthorization() async -> GuestAuthorizationStatus {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        return await authorizationStatus()
    }

    func pending() async -> [PendingGuestNotification] {
        await center.pendingNotificationRequests().map(Self.pending)
    }

    func add(_ plan: GuestNotificationPlan) async throws {
        try await center.add(Self.request(plan))
    }

    func remove(ids: [String]) async {
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    static func request(_ plan: GuestNotificationPlan) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = plan.title
        content.subtitle = plan.subtitle
        content.body = plan.body
        if plan.hasSound { content.sound = .default }
        content.badge = plan.badge.map { NSNumber(value: $0) }
        content.userInfo = plan.userInfo
        // One thread per app in Notification Center.
        content.threadIdentifier = plan.userInfo[GuestNotificationPlan.guestProjectKey] ?? ""
        return UNNotificationRequest(identifier: plan.identifier, content: content, trigger: trigger(plan.trigger))
    }

    private static func trigger(_ spec: GuestTriggerSpec) -> UNNotificationTrigger {
        switch spec {
        case .interval(let seconds, let repeats): UNTimeIntervalNotificationTrigger(timeInterval: seconds, repeats: repeats)
        case .calendar(let components, let repeats): UNCalendarNotificationTrigger(dateMatching: components, repeats: repeats)
        }
    }

    private static func pending(_ request: UNNotificationRequest) -> PendingGuestNotification {
        let (next, repeats): (Date?, Bool) = switch request.trigger {
        case let trigger as UNTimeIntervalNotificationTrigger: (trigger.nextTriggerDate(), trigger.repeats)
        case let trigger as UNCalendarNotificationTrigger: (trigger.nextTriggerDate(), trigger.repeats)
        case let trigger?: (nil, trigger.repeats)
        case nil: (nil, false)
        }
        return PendingGuestNotification(id: request.identifier, title: request.content.title, body: request.content.body,
                                        nextFireDate: next, repeats: repeats)
    }

    private static func status(_ status: UNAuthorizationStatus) -> GuestAuthorizationStatus {
        switch status {
        case .authorized, .ephemeral: .authorized
        case .provisional: .provisional
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .denied
        }
    }
}
