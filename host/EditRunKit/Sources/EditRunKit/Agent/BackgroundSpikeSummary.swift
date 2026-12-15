import Foundation

/// One line of a background-spike run's `bgspike.jsonl`. `t` is seconds since the run started.
public struct BackgroundSpikeEvent: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case submitAttempt, submitted, submitRefused, registerFailed, launchHandler, phase, buildFinished, progress, expired
        case taskCompleted, activityStart, activityUpdate, activityEnd, notification, networkProbe, finish
    }
    public enum AppState: String, Codable, Sendable { case foreground, background }

    public let t: Double
    public let kind: Kind
    public let app: AppState
    /// Kind-specific number: build seconds, progress fraction, probe latency.
    public let value: Double?
    public let footprintMB: Double?
    public let detail: String?

    public init(t: Double, kind: Kind, app: AppState, value: Double? = nil, footprintMB: Double? = nil, detail: String? = nil) {
        self.t = t; self.kind = kind; self.app = app
        self.value = value; self.footprintMB = footprintMB; self.detail = detail
    }
}

/// What a background-spike run showed, derived from its event log.
public struct BackgroundSpikeSummary: Codable, Equatable, Sendable {
    public let submitted: Bool
    public let refusedReason: String?
    /// Seconds in the background before expiry, task completion or the return to the foreground.
    public let bgSurvivalSeconds: Double
    public let fgBuildMedian: Double?
    public let bgBuildMedian: Double?
    public let expiredAt: Double?
    /// No `finish` event: the app died mid-run.
    public let killed: Bool
    public let activityUpdates: Int
    public let peakFootprintMB: Double?

    public static func summarize(_ events: [BackgroundSpikeEvent]) -> BackgroundSpikeSummary {
        let expiredAt = events.first { $0.kind == .expired }?.t
        let finishedAt = events.first { $0.kind == .finish }?.t
        let survival = survivalSeconds(events, fallbackEnd: finishedAt ?? events.last?.t)
        return BackgroundSpikeSummary(
            submitted: events.contains { $0.kind == .submitted },
            refusedReason: events.first { $0.kind == .submitRefused || $0.kind == .registerFailed }?.detail,
            bgSurvivalSeconds: survival,
            fgBuildMedian: median(buildSeconds(events, in: .foreground)),
            bgBuildMedian: median(buildSeconds(events, in: .background)),
            expiredAt: expiredAt,
            killed: finishedAt == nil,
            activityUpdates: events.filter { $0.kind == .activityUpdate }.count,
            peakFootprintMB: events.compactMap(\.footprintMB).max())
    }

    /// From the first background event to the earliest of expiry, task completion, return to the foreground,
    /// or (when none happened) the finish or last event. The pause and later requests don't count.
    private static func survivalSeconds(_ events: [BackgroundSpikeEvent], fallbackEnd: Double?) -> Double {
        guard let startIndex = events.firstIndex(where: { $0.app == .background }) else { return 0 }
        let start = events[startIndex].t
        let end = events[(startIndex + 1)...].first { $0.kind == .expired || $0.kind == .taskCompleted || $0.app == .foreground }?.t
        return max(0, (end ?? fallbackEnd ?? start) - start)
    }

    private static func buildSeconds(_ events: [BackgroundSpikeEvent], in state: BackgroundSpikeEvent.AppState) -> [Double] {
        events.filter { $0.kind == .buildFinished && $0.app == state }.compactMap(\.value)
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted(), mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
