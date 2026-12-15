import Foundation

/// Guest notifications are scheduled under Appwright's own identifiers, `guest.<projectID>.<guest id>`, so one app can
/// never name another's (or Appwright's own) notifications.
public enum GuestNotificationID {
    public static let prefix = "guest."

    public static func make(projectID: UUID, id: String) -> String {
        projectPrefix(projectID) + id
    }

    /// The guest's own id for a notification of `projectID`, or nil when it belongs to anyone else.
    public static func guestID(_ identifier: String, in projectID: UUID) -> String? {
        let prefix = projectPrefix(projectID)
        guard identifier.hasPrefix(prefix) else { return nil }
        return String(identifier.dropFirst(prefix.count))
    }

    public static func projectID(of identifier: String) -> UUID? {
        guard isGuest(identifier) else { return nil }
        let rest = identifier.dropFirst(prefix.count)
        guard let dot = rest.firstIndex(of: ".") else { return nil }
        return UUID(uuidString: String(rest[..<dot]))
    }

    public static func isGuest(_ identifier: String) -> Bool { identifier.hasPrefix(prefix) }

    static func projectPrefix(_ projectID: UUID) -> String { "\(prefix)\(projectID.uuidString)." }
}

/// The trigger Appwright schedules, range-checked.
public enum GuestTriggerSpec: Equatable, Sendable {
    case interval(TimeInterval, repeats: Bool)
    case calendar(DateComponents, repeats: Bool)

    public var repeats: Bool {
        switch self {
        case .interval(_, let repeats), .calendar(_, let repeats): repeats
        }
    }
}

/// Everything the host needs to schedule one guest notification, free of UserNotifications types.
public struct GuestNotificationPlan: Equatable, Sendable {
    public static let deepLinkKey = "deepLink"
    public static let guestProjectKey = "guestProject"

    public let identifier: String
    public let title: String
    public let subtitle: String
    public let body: String
    public let hasSound: Bool
    /// nil (leave the badge alone), 0 or 1: Appwright's icon stands for every app, so a count means nothing.
    public let badge: Int?
    public let trigger: GuestTriggerSpec
    /// `deepLink` reopens the app (`appwright://run/<projectID>`); `guestProject` marks it as a guest's.
    public let userInfo: [String: String]

    public static func make(content: GuestNotificationContent, projectID: UUID) -> Result<GuestNotificationPlan, GuestNotifyError> {
        trigger(content.trigger).map { trigger in
            GuestNotificationPlan(
                identifier: GuestNotificationID.make(projectID: projectID, id: content.id),
                title: content.title, subtitle: content.subtitle, body: content.body, hasSound: content.hasSound,
                badge: content.badge.map { min(max($0, 0), 1) }, trigger: trigger,
                userInfo: [deepLinkKey: RunLink.url(projectID: projectID).absoluteString,
                           guestProjectKey: projectID.uuidString])
        }
    }

    private static func trigger(_ request: GuestTriggerRequest) -> Result<GuestTriggerSpec, GuestNotifyError> {
        switch request {
        case .interval(let seconds, let repeats):
            guard seconds.isFinite, seconds > 0 else { return .failure(.invalidTrigger) }
            guard !repeats || seconds >= GuestNotifyLimits.minRepeatingInterval else {
                return .failure(.repeatingIntervalTooShort)
            }
            return .success(.interval(seconds, repeats: repeats))
        case .calendar(let fields, let repeats):
            guard let components = components(fields) else { return .failure(.invalidTrigger) }
            return .success(.calendar(components, repeats: repeats))
        }
    }

    private static let ranges: [(WritableKeyPath<DateComponents, Int?>, KeyPath<GuestCalendarFields, Int?>, ClosedRange<Int>)] = [
        (\.year, \.year, 1...9999), (\.month, \.month, 1...12), (\.day, \.day, 1...31), (\.weekday, \.weekday, 1...7),
        (\.hour, \.hour, 0...23), (\.minute, \.minute, 0...59), (\.second, \.second, 0...59),
    ]

    /// The fields as `DateComponents`, or nil when none is set or any is out of range.
    private static func components(_ fields: GuestCalendarFields) -> DateComponents? {
        var components = DateComponents()
        var any = false
        for (target, source, range) in ranges {
            guard let value = fields[keyPath: source] else { continue }
            guard range.contains(value) else { return nil }
            components[keyPath: target] = value
            any = true
        }
        return any ? components : nil
    }
}
