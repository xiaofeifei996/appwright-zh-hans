import Foundation

/// The phases of one Build & Run, in order. `launch` (the guest's first scene) is timed by the launcher, not the pipeline.
enum BuildPhase: String, Codable, CaseIterable, Sendable {
    case frontend, link, package, launch
}

struct PhaseTiming: Codable, Equatable, Sendable {
    let phase: BuildPhase
    let milliseconds: Double
}

/// Wall-clock timing for pipeline steps.
enum BuildPhaseTimer {
    static func measure<T>(_ body: () throws -> T) rethrows -> (value: T, milliseconds: Double) {
        let clock = ContinuousClock()
        let start = clock.now
        let value = try body()
        return (value, milliseconds(start.duration(to: clock.now)))
    }

    static func milliseconds(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }
}
