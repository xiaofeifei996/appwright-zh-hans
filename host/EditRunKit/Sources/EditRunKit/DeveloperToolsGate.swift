import Foundation
import Observation

/// Where the unlock is kept. `UserDefaults` in the app; a private suite in tests and screenshot scenes.
public protocol DeveloperToolsStorage: AnyObject {
    func bool(forKey key: String) -> Bool
    func set(_ value: Bool, forKey key: String)
}

extension UserDefaults: DeveloperToolsStorage {}

/// Whether Settings shows its Developer section. Debug builds always do. Release builds hide it until the version
/// row is tapped `tapsToUnlock` times, Android-style; the unlock persists until "Hide Developer Tools" relocks it.
@MainActor @Observable
public final class DeveloperToolsGate {
    public static let tapsToUnlock = 7
    static let storageKey = "developerToolsUnlocked"

    /// Debug builds: the section is always there and taps do nothing.
    public let isAlwaysVisible: Bool
    public private(set) var isUnlocked: Bool
    public var isVisible: Bool { isAlwaysVisible || isUnlocked }

    @ObservationIgnored private let storage: any DeveloperToolsStorage
    @ObservationIgnored private var taps = 0

    public init(storage: any DeveloperToolsStorage, isAlwaysVisible: Bool) {
        self.storage = storage
        self.isAlwaysVisible = isAlwaysVisible
        isUnlocked = storage.bool(forKey: Self.storageKey)
    }

    /// One tap on the version row. True only for the tap that unlocks, so the caller can confirm it.
    @discardableResult
    public func registerVersionTap() -> Bool {
        guard !isVisible else { return false }
        taps += 1
        guard taps >= Self.tapsToUnlock else { return false }
        taps = 0
        isUnlocked = true
        storage.set(true, forKey: Self.storageKey)
        return true
    }

    /// "Hide Developer Tools": back to locked, here and after a relaunch.
    public func lock() {
        taps = 0
        isUnlocked = false
        storage.set(false, forKey: Self.storageKey)
    }
}
