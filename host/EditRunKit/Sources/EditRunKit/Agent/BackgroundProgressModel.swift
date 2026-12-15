import Foundation

/// Progress for the system's continued-processing task: `turnCap × unitsPerTurn` units, whole turns plus sub-unit ticks
/// (one a second while the task runs) so the bar keeps moving inside a long turn; a turn has room for ten minutes of them. Value type; every step returns a new model.
public struct BackgroundProgressModel: Equatable, Sendable {
    public enum Reading: Equatable, Sendable {
        case determinate(completed: Int, total: Int)
        case indeterminate
    }

    public static let unitsPerTurn = 700
    static let maxSub = unitsPerTurn - 1

    public let turnCap: Int
    /// The current turn, 1-based like the runner's `.thinking(turn:)`; 0 before the first turn starts.
    public let turns: Int
    public let sub: Int
    /// Set from the Phase 0 verdict: report indeterminate progress while building only if that doesn't trigger expiry.
    public let indeterminateDuringBuilds: Bool

    public init(turnCap: Int, turns: Int = 0, sub: Int = 0, indeterminateDuringBuilds: Bool = false) {
        self.turnCap = max(turnCap, 1); self.turns = max(turns, 0); self.sub = min(max(sub, 0), Self.maxSub)
        self.indeterminateDuringBuilds = indeterminateDuringBuilds
    }

    /// One second of the task running, or one build phase.
    public func ticked() -> BackgroundProgressModel { with(turns: turns, sub: sub + 1) }

    /// A turn began; earlier or repeated turn numbers are ignored so progress never goes backwards.
    public func startingTurn(_ turn: Int) -> BackgroundProgressModel {
        // Ticks before the first turn carry over, so starting turn 1 can't move the bar back.
        turn > turns ? with(turns: turn, sub: turns == 0 ? sub : 0) : self
    }

    public func reading(isBuilding: Bool = false) -> Reading {
        if isBuilding && indeterminateDuringBuilds { return .indeterminate }
        let total = turnCap * Self.unitsPerTurn
        return .determinate(completed: min(max(turns - 1, 0) * Self.unitsPerTurn + sub, total), total: total)
    }

    private func with(turns: Int, sub: Int) -> BackgroundProgressModel {
        .init(turnCap: turnCap, turns: turns, sub: sub, indeterminateDuringBuilds: indeterminateDuringBuilds)
    }
}
