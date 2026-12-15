import EditRunKit
import Foundation

/// The Notifications sheet's screenshot scenes (P-12): a scheduler over an in-memory center, seeded for the open project.
enum NotificationsDemo {
    case empty, list

    @MainActor private static var schedulers: [UUID: GuestNotificationScheduler] = [:]

    /// One scheduler per project for the scene's lifetime, so Remove All acts on what the sheet shows.
    @MainActor
    func scheduler(projectID: UUID) -> GuestNotificationScheduler {
        if let existing = Self.schedulers[projectID] { return existing }
        let center = DemoGuestNotificationCenter(items: self == .list ? Self.items(projectID: projectID) : [])
        let scheduler = GuestNotificationScheduler(center: center)
        Self.schedulers[projectID] = scheduler
        return scheduler
    }

    private static func items(projectID: UUID) -> [PendingGuestNotification] {
        let now = Date()
        let id = { GuestNotificationID.make(projectID: projectID, id: $0) }
        return [
            PendingGuestNotification(id: id("water"), title: "Drink Water", body: "Time for a glass. You're at 3 of 8 today.",
                                     nextFireDate: now.addingTimeInterval(25 * 60), repeats: true),
            PendingGuestNotification(id: id("standup"), title: "", body: "Standup starts in 5 minutes",
                                     nextFireDate: now.addingTimeInterval(20 * 3600), repeats: true),
            PendingGuestNotification(id: id("tea"), title: "Tea's Ready", body: "",
                                     nextFireDate: now.addingTimeInterval(4 * 60), repeats: false),
            PendingGuestNotification(id: id("review"), title: "Weekly Review", body: "Look back at what you finished this week.",
                                     nextFireDate: now.addingTimeInterval(3 * 86_400), repeats: true),
            // Appwright's own and another app's never show in this app's sheet.
            PendingGuestNotification(id: "agent.done", title: "Agent finished", body: "", nextFireDate: nil, repeats: false),
            PendingGuestNotification(id: GuestNotificationID.make(projectID: UUID(), id: "other"), title: "Other App",
                                     body: "", nextFireDate: now, repeats: false),
        ]
    }
}

/// An in-memory center for the screenshot scenes; it never shows a prompt or schedules anything.
@MainActor
private final class DemoGuestNotificationCenter: GuestNotificationCenter {
    private var items: [PendingGuestNotification]
    init(items: [PendingGuestNotification]) { self.items = items }

    func authorizationStatus() async -> GuestAuthorizationStatus { .authorized }
    func requestAuthorization() async -> GuestAuthorizationStatus { .authorized }
    func pending() async -> [PendingGuestNotification] { items }
    func add(_ plan: GuestNotificationPlan) async throws {}
    func remove(ids: [String]) async { items.removeAll { ids.contains($0.id) } }
}
