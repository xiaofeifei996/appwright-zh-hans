import Foundation

/// The Apple frameworks beyond SwiftUI that the SDK slice carries for guest apps, and the caveat the agent is given
/// about the ones that need user permission. Entitlement-gated frameworks (HealthKit, HomeKit, CloudKit, push) are not
/// offered: CloudKit's stub files are in the slice (other frameworks link it) but the prompt never lists it.
/// CoreML has no bundled models: a guest has nowhere to get one until project files add assets.
public enum GuestFrameworks {
    public static let available = [
        "AVFoundation", "AVKit", "Vision", "CoreML", "MapKit", "PhotosUI", "Speech", "CoreLocation",
        "SwiftData", "CoreMotion", "Charts", "Contacts", "EventKit", "WebKit", "SpriteKit", "SceneKit",
        "NaturalLanguage", "CoreHaptics", "UserNotifications",
    ]

    /// What the agent is told next to a framework's name.
    static let annotations = ["CoreML": "no bundled models", "UserNotifications": "local only"]

    /// How local notifications behave (P-12): inside Appwright the host schedules them; an exported app uses the real API.
    public static let notificationsNote =
        "Local notifications work: request authorization, then schedule with time-interval or calendar triggers. "
        + "No custom sounds, attachments, actions or location triggers. Inside Appwright, tapping a notification reopens the app. "
        + "In an exported app, set a UNUserNotificationCenterDelegate if the app must handle taps itself."

    /// `available` as the prompt lists it: "AVFoundation, ..., CoreML (no bundled models), ...".
    static var promptList: String {
        available.map { name in annotations[name].map { "\(name) (\($0))" } ?? name }.joined(separator: ", ")
    }

    /// The offered frameworks that show a system permission prompt, and what for. Every key is in `available`.
    static let permissionPrompts: [String: String] = [
        "AVFoundation": "camera, microphone",
        "CoreLocation": "location",
        "Speech": "speech recognition",
        "CoreMotion": "motion",
        "Contacts": "contacts",
        "EventKit": "calendar, reminders",
    ]

    /// Capabilities that need an entitlement or a process Appwright can't provide; importing them fails or does nothing.
    public static let unavailable =
        "push notifications, iCloud and CloudKit, HealthKit, HomeKit, Siri and App Intents, Apple Pay, NFC, App Groups, "
        + "CoreBluetooth, LocalAuthentication (Face ID), Photos (direct photo library access; use PhotosPicker), "
        + "and extensions such as widgets"

    /// Updated to what actually works once the device probe has run.
    public static var capabilityNote: String {
        let prompting = permissionPrompts.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value))" }.joined(separator: "; ")
        return "These show a system permission prompt: \(prompting). PhotosPicker (PhotosUI) needs no permission. "
            + "Camera, microphone, location, speech recognition and the others may be unavailable; "
            + "check authorization and handle denial gracefully."
    }
}
