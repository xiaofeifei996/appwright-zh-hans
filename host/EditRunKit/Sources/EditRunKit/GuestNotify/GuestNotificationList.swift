import Foundation

/// The Notifications sheet's rows: a project's pending guest notifications, soonest first.
public enum GuestNotificationList {
    public struct Row: Identifiable, Equatable, Sendable {
        /// The guest's own identifier.
        public let id: String
        /// The notification's title, else its body, else its identifier.
        public let title: String
        /// The body under a title; nil when the body is the title or empty.
        public let detail: String?
        public let nextFireDate: Date?
        public let repeatLabel: String?
    }

    public static func rows(_ pending: [PendingGuestNotification]) -> [Row] {
        pending.sorted(by: isSooner).map { item in
            let title = [item.title, item.body, item.id].first { !$0.isEmpty } ?? item.id
            let detail = !item.title.isEmpty && !item.body.isEmpty ? item.body : nil
            return Row(id: item.id, title: title, detail: detail, nextFireDate: item.nextFireDate,
                       repeatLabel: item.repeats ? "Repeats" : nil)
        }
    }

    /// Soonest first; an unknown date after every known one; ties by identifier so the order is stable.
    private static func isSooner(_ a: PendingGuestNotification, _ b: PendingGuestNotification) -> Bool {
        switch (a.nextFireDate, b.nextFireDate) {
        case let (x?, y?) where x != y: x < y
        case (.some, nil): true
        case (nil, .some): false
        default: a.id < b.id
        }
    }
}
