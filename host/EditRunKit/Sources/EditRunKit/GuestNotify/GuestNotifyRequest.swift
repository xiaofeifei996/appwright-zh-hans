import Foundation

/// The calendar fields a guest's `UNCalendarNotificationTrigger` named; nil fields are unset.
public struct GuestCalendarFields: Codable, Equatable, Sendable {
    public var year: Int?, month: Int?, day: Int?, weekday: Int?, hour: Int?, minute: Int?, second: Int?

    public init(year: Int? = nil, month: Int? = nil, day: Int? = nil, weekday: Int? = nil,
                hour: Int? = nil, minute: Int? = nil, second: Int? = nil) {
        self.year = year; self.month = month; self.day = day; self.weekday = weekday
        self.hour = hour; self.minute = minute; self.second = second
    }
}

/// The trigger as the guest asked for it, before range checks (`GuestNotificationPlan` does those).
public enum GuestTriggerRequest: Equatable, Sendable {
    case interval(TimeInterval, repeats: Bool)
    case calendar(GuestCalendarFields, repeats: Bool)
}

/// The parts of a guest's `UNNotificationRequest` Appwright forwards.
public struct GuestNotificationContent: Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let body: String
    public let hasSound: Bool
    public let badge: Int?
    public let trigger: GuestTriggerRequest

    public init(id: String, title: String, subtitle: String, body: String, hasSound: Bool, badge: Int?,
                trigger: GuestTriggerRequest) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.body = body
        self.hasSound = hasSound; self.badge = badge; self.trigger = trigger
    }
}

/// One request file the P-12 guest hook writes (`notify-<token>.json`). Everything in it comes from the guest, so
/// `decode` is the only way in and it refuses anything outside the wire format.
public enum GuestNotifyRequest: Equatable, Sendable {
    case authorize
    case settings
    case add(GuestNotificationContent)
    case remove(ids: [String])
    case removeAll

    public static let version = 1

    public static func decode(_ data: Data) -> Result<GuestNotifyRequest, GuestNotifyError> {
        guard data.count <= GuestNotifyLimits.maxRequestBytes else { return .failure(.tooLarge) }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { return .failure(.malformed) }
        guard wire.v == version else { return .failure(.unsupportedVersion) }
        switch wire.op {
        case "authorize": return .success(.authorize)
        case "settings": return .success(.settings)
        case "removeAll": return .success(.removeAll)
        case "remove": return remove(wire)
        case "add": return add(wire).map(GuestNotifyRequest.add)
        default: return .failure(.unknownOp)
        }
    }

    /// The request's `seq`: the hook numbers calls 1, 2, 3... in the guest's call order. Nil when absent or not positive.
    public static func sequence(of data: Data) -> Int? {
        guard data.count <= GuestNotifyLimits.maxRequestBytes,
              let seq = (try? JSONDecoder().decode(Sequenced.self, from: data))?.seq, seq > 0 else { return nil }
        return seq
    }

    private struct Sequenced: Decodable { let seq: Int? }

    private struct Wire: Decodable {
        struct Trigger: Decodable {
            let interval: Double?
            let calendar: GuestCalendarFields?
            let repeats: Bool?
        }
        let v: Int
        let op: String
        let id: String?, title: String?, subtitle: String?, body: String?, sound: String?
        let badge: Int?
        let trigger: Trigger?
        let unsupported: [String]?
        let ids: [String]?
    }

    private static func remove(_ wire: Wire) -> Result<GuestNotifyRequest, GuestNotifyError> {
        guard let ids = wire.ids else { return .failure(.malformed) }
        guard ids.allSatisfy(isValidID) else { return .failure(.invalidID) }
        return .success(.remove(ids: ids))
    }

    private static func add(_ wire: Wire) -> Result<GuestNotificationContent, GuestNotifyError> {
        if let feature = wire.unsupported?.first { return .failure(.unsupported(feature)) }
        if let sound = wire.sound, sound != "default" { return .failure(.unsupported("customSound")) }
        guard let id = wire.id, isValidID(id) else { return .failure(.invalidID) }
        let title = wire.title ?? "", subtitle = wire.subtitle ?? "", body = wire.body ?? ""
        if title.count > GuestNotifyLimits.maxTitleLength { return .failure(.tooLong("title")) }
        if subtitle.count > GuestNotifyLimits.maxTitleLength { return .failure(.tooLong("subtitle")) }
        if body.count > GuestNotifyLimits.maxBodyLength { return .failure(.tooLong("body")) }
        guard !title.isEmpty || !body.isEmpty else { return .failure(.noContent) }
        guard let trigger = trigger(wire.trigger) else { return .failure(.invalidTrigger) }
        return .success(GuestNotificationContent(id: id, title: title, subtitle: subtitle, body: body,
                                                 hasSound: wire.sound != nil, badge: wire.badge, trigger: trigger))
    }

    private static func trigger(_ wire: Wire.Trigger?) -> GuestTriggerRequest? {
        guard let wire else { return nil }
        let repeats = wire.repeats ?? false
        switch (wire.interval, wire.calendar) {
        case (let interval?, nil): return .interval(interval, repeats: repeats)
        case (nil, let calendar?): return .calendar(calendar, repeats: repeats)
        default: return nil
        }
    }

    /// 1–128 UTF-8 bytes with no control characters: it becomes part of a notification identifier.
    static func isValidID(_ id: String) -> Bool {
        let bytes = id.utf8.count
        return bytes >= 1 && bytes <= GuestNotifyLimits.maxIDBytes
            && !id.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}
