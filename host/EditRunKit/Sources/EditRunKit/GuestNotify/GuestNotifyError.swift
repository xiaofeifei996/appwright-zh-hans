import Foundation

/// Why a guest's notification request was refused. `message` is what the guest's completion handler sees, so it
/// says what to change in plain words and never echoes the guest's own strings back.
public enum GuestNotifyError: Error, Equatable, Sendable {
    case malformed
    case unsupportedVersion
    case unknownOp
    /// A feature the hook found that Appwright can't forward (`attachments`, `customSound`, `category`, `location`,
    /// `otherTrigger`, or anything newer).
    case unsupported(String)
    case invalidID
    case tooLong(String)
    case noContent
    case invalidTrigger
    case repeatingIntervalTooShort
    case tooManyForApp
    case tooManyTotal
    case tooLarge
    case schedulingFailed

    public var message: String {
        switch self {
        case .malformed: "The notification request couldn't be read."
        case .unsupportedVersion: "This notification request format isn't supported."
        case .unknownOp: "This notification call isn't supported."
        case .unsupported(let feature): Self.unsupportedMessage(feature)
        case .invalidID: "The notification identifier must be 1–128 bytes of text with no control characters."
        case .tooLong(let field): "The notification \(field) is too long."
        case .noContent: "A notification needs a title or a body."
        case .invalidTrigger: "The notification trigger isn't valid."
        case .repeatingIntervalTooShort: "A repeating time-interval trigger must be at least 60 seconds."
        case .tooManyForApp: "This app has too many scheduled notifications (at most \(GuestNotifyLimits.perProject))."
        case .tooManyTotal: "Too many notifications are scheduled across all apps (at most \(GuestNotifyLimits.total))."
        case .tooLarge: "The notification request is too large."
        case .schedulingFailed: "The notification couldn't be scheduled."
        }
    }

    private static func unsupportedMessage(_ feature: String) -> String {
        switch feature {
        case "attachments": "Attachments aren't supported in Appwright."
        case "customSound": "Custom sounds aren't supported in Appwright; use the default sound."
        case "category": "Notification actions and categories aren't supported in Appwright."
        case "location": "Location triggers aren't supported in Appwright."
        case "otherTrigger": "Only time-interval and calendar triggers are supported in Appwright."
        default: "This notification feature isn't supported in Appwright."
        }
    }
}

public enum GuestNotifyLimits {
    /// Pending guest notifications per project, and across all projects (iOS keeps at most 64 per app; Appwright's
    /// own notifications use the rest).
    public static let perProject = 20
    public static let total = 60
    public static let maxRequestBytes = 16 * 1024
    public static let maxReplyBytes = 1024
    public static let maxIDBytes = 128
    public static let maxTitleLength = 256
    public static let maxBodyLength = 2048
    /// iOS refuses a repeating time-interval trigger shorter than this.
    public static let minRepeatingInterval: TimeInterval = 60
}
