import Foundation

/// Decides which What's New entries a launch shows. Pure over injected entries, build and storage.
@MainActor
public struct WhatsNewFlow {
    nonisolated static let lastSeenKey = "whatsNewLastSeenBuild"

    private let entries: [WhatsNew.Entry]
    private let currentBuild: Int
    private let storage: UserDefaults

    public init(entries: [WhatsNew.Entry] = WhatsNew.entries, currentBuild: Int, storage: UserDefaults) {
        self.entries = entries
        self.currentBuild = currentBuild
        self.storage = storage
    }

    private var lastSeen: Int {
        storage.object(forKey: Self.lastSeenKey) as? Int ?? WhatsNew.baselineBuild
    }

    /// Entries newer than the last one seen, up to the current build, newest first. Nothing on a fresh install
    /// (the welcome flow covers it), the same build, or a downgrade.
    public func pending() -> [WhatsNew.Entry] {
        guard storage.bool(forKey: WelcomeFlow.completedKey) else { return [] }
        let seen = lastSeen
        return entries.filter { seen < $0.build && $0.build <= currentBuild }.sorted { $0.build > $1.build }
    }

    /// Moves the last-seen build forward to the current one; never lowers it.
    public func markSeen() {
        storage.set(max(lastSeen, currentBuild), forKey: Self.lastSeenKey)
    }
}
