import Foundation

/// The verdict-relevant facts of one in-process compile+link run.
public struct Gate0Run: Codable, Equatable, Sendable {
    public let index: Int
    public let frontendRC: Int32
    public let linkRC: Int32
    public let canRunAgain: Bool
    /// nil when `out` was missing or unparseable; the verdict fails such a run.
    public let outHash: String?
    public let footprintAfter: UInt64

    public init(index: Int, frontendRC: Int32, linkRC: Int32, canRunAgain: Bool, outHash: String?, footprintAfter: UInt64) {
        self.index = index; self.frontendRC = frontendRC; self.linkRC = linkRC
        self.canRunAgain = canRunAgain; self.outHash = outHash; self.footprintAfter = footprintAfter
    }
}

public struct Gate0Verdict: Codable, Equatable, Sendable {
    public let pass: Bool
    public let reasons: [String]

    /// Footprint growth allowed over run 2 (the first warm run) before the gate fails.
    public static let footprintBudget: UInt64 = 50 << 20

    /// Note: `canRunAgain` is informational for now. lld only reports false from inside a
    /// CrashRecoveryContext, which the shim doesn't enable, so that rule cannot fire today.
    ///
    /// `expected` is the number of runs the harness meant to do; fewer recorded means it crashed.
    public static func evaluate(_ runs: [Gate0Run], expected: Int) -> Gate0Verdict {
        var reasons: [String] = []
        if runs.count < expected { reasons.append("only \(runs.count)/\(expected) runs recorded (crash?)") }
        let first = runs.first
        let baseline = runs.first { $0.index == 2 }
        for run in runs {
            if run.frontendRC != 0 || run.linkRC != 0 {
                reasons.append("run \(run.index): rc fe=\(run.frontendRC) ld=\(run.linkRC)")
            }
            if !run.canRunAgain { reasons.append("run \(run.index): linker canRunAgain == false") }
            if run.outHash == nil {
                reasons.append("run \(run.index): no out hash (missing or unreadable output)")
            } else if let first, run.outHash != first.outHash {
                reasons.append("run \(run.index): out hash differs from run 1")
            }
            if let baseline, run.index > 2, run.footprintAfter > baseline.footprintAfter,
               run.footprintAfter - baseline.footprintAfter > footprintBudget {
                let mb = (run.footprintAfter - baseline.footprintAfter) >> 20
                reasons.append("run \(run.index): footprint +\(mb) MiB over run 2 (budget \(footprintBudget >> 20))")
            }
        }
        return Gate0Verdict(pass: reasons.isEmpty, reasons: reasons)
    }
}
