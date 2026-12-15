import Foundation

/// How a notification shows while Appwright is in the foreground. A guest's (P-12) shows as a banner: its app isn't
/// what the user is looking at, or is, inside Appwright, with no delegate of its own to show it. Appwright's own
/// notifications stay hidden there, as before.
public enum GuestNotificationPresentation {
    /// The UserNotifications presentation options this maps to, without depending on that framework.
    public struct Options: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let banner = Options(rawValue: 1 << 0)
        public static let list = Options(rawValue: 1 << 1)
        public static let sound = Options(rawValue: 1 << 2)
    }

    public static func foreground(userInfo: [AnyHashable: Any]) -> Options {
        guard let project = userInfo[GuestNotificationPlan.guestProjectKey] as? String, UUID(uuidString: project) != nil else {
            return []
        }
        return [.banner, .list, .sound]
    }
}
