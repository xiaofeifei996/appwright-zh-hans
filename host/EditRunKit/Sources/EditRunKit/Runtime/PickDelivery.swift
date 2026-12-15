import Foundation

/// When a system document picker's result may be handed over. For `asCopy` the system can dismiss the picker before
/// it finishes copying and calls back, so a pick is delivered only once the picker is gone *and* has reported; a
/// picker that is gone and reports nothing within a grace period counts as cancelled, so its button never goes dead.
/// A copy that finishes after the grace period is still delivered. Pure: the caller owns the timer and the UI.
public struct PickDelivery: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// The picker is gone and has not reported: start the grace timer.
        case startGrace
        /// Done: close the presentation, then report `urls` unless empty (a cancel).
        case finish([URL])
    }

    private var isDismissed = false
    private var outcome: [URL]?
    private var isFinished = false
    private var hasGivenUp = false

    public init() {}

    public mutating func dismissed() -> Action? {
        isDismissed = true
        return outcome == nil ? (isFinished ? nil : .startGrace) : finishIfReady()
    }

    public mutating func picked(_ urls: [URL]) -> Action? {
        outcome = urls
        return finishIfReady()
    }

    /// The Cancel button or a swipe: nothing was chosen.
    public mutating func cancelled() -> Action? { picked([]) }

    /// The grace period ended. A picker that never reported is released as cancelled.
    public mutating func graceElapsed() -> Action? {
        guard isDismissed, outcome == nil, !isFinished else { return nil }
        hasGivenUp = true
        isFinished = true
        return .finish([])
    }

    private mutating func finishIfReady() -> Action? {
        guard let urls = outcome else { return nil }
        // After giving up, only a real late pick is still delivered, once.
        if hasGivenUp { hasGivenUp = false; return urls.isEmpty ? nil : .finish(urls) }
        guard isDismissed, !isFinished else { return nil }
        isFinished = true
        return .finish(urls)
    }
}
