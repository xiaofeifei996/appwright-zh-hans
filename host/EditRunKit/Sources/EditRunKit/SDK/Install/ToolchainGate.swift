import Foundation

/// The app's one-at-a-time compile/link lock, as the SDK installer sees it. A build reads the SDK by
/// path the whole time it runs, so the SDK may only be removed while holding this lock.
public struct ToolchainGate: Sendable {
    /// Whether a build holds the lock now.
    public let isBusy: @Sendable () -> Bool
    /// Runs `body` holding the lock, so no build can start meanwhile; false, without running it,
    /// when a build already holds it.
    public let runExclusive: @Sendable (_ body: () -> Void) -> Bool

    public init(isBusy: @escaping @Sendable () -> Bool, runExclusive: @escaping @Sendable (_ body: () -> Void) -> Bool) {
        self.isBusy = isBusy
        self.runExclusive = runExclusive
    }

    /// No builds in this process (tests, the E2E).
    public static let unguarded = ToolchainGate(isBusy: { false }, runExclusive: { $0(); return true })
}

/// Why the SDK couldn't be deleted.
public enum SDKDeleteError: Error, Equatable, Sendable {
    /// A build is reading the SDK; delete it once the build finishes.
    case buildInProgress
}
