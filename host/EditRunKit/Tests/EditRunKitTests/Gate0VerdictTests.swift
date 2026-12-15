import Testing
@testable import EditRunKit

private let mib: UInt64 = 1 << 20

private func run(_ i: Int, rc: Int32 = 0, again: Bool = true, hash: String? = "aa", fp: UInt64 = 200 * (1 << 20)) -> Gate0Run {
    Gate0Run(index: i, frontendRC: rc, linkRC: 0, canRunAgain: again, outHash: hash, footprintAfter: fp)
}

struct Gate0VerdictTests {
    private func runs(_ n: Int) -> [Gate0Run] { (1...n).map { run($0) } }

    @Test func allPassing() {
        let v = Gate0Verdict.evaluate(runs(10), expected: 10)
        #expect(v.pass)
        #expect(v.reasons.isEmpty)
    }

    @Test func failsOnNonzeroReturnCode() {
        var r = runs(10); r[3] = run(4, rc: 1)
        let v = Gate0Verdict.evaluate(r, expected: 10)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("run 4") && $0.contains("rc") })
    }

    @Test func failsOnLinkReturnCode() {
        var r = runs(10)
        r[2] = Gate0Run(index: 3, frontendRC: 0, linkRC: 126, canRunAgain: true, outHash: "aa", footprintAfter: 200 * mib)
        #expect(!Gate0Verdict.evaluate(r, expected: 10).pass)
    }

    @Test func failsWhenLinkerCannotRunAgain() {
        var r = runs(10); r[1] = run(2, again: false)
        let v = Gate0Verdict.evaluate(r, expected: 10)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("canRunAgain") })
    }

    @Test func failsWhenAnyRunHasNoOutputHash() {
        let r = (1...3).map { run($0, hash: nil) }  // all missing must not compare equal
        let v = Gate0Verdict.evaluate(r, expected: 3)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("run 1") && $0.contains("no out hash") })
    }

    @Test func failsWhenOutputHashDiffersFromRunOne() {
        var r = runs(10); r[6] = run(7, hash: "bb")
        let v = Gate0Verdict.evaluate(r, expected: 10)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("run 7") && $0.contains("hash") })
    }

    @Test func failsWhenFootprintGrowsPast50MiBOverRunTwo() {
        var r = runs(10); r[9] = run(10, fp: 200 * mib + 51 * mib)
        let v = Gate0Verdict.evaluate(r, expected: 10)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("footprint") })
    }

    @Test func footprintGrowthWithinBudgetPasses() {
        var r = runs(10); r[9] = run(10, fp: 200 * mib + 50 * mib)
        #expect(Gate0Verdict.evaluate(r, expected: 10).pass)
    }

    @Test func footprintShrinkingNeverFails() {
        var r = runs(10); r[9] = run(10, fp: 10 * mib)
        #expect(Gate0Verdict.evaluate(r, expected: 10).pass)
    }

    @Test func coldRunOneFootprintIsExemptFromGrowthRule() {
        var r = runs(10); r[0] = run(1, fp: 900 * mib)
        #expect(Gate0Verdict.evaluate(r, expected: 10).pass)
    }

    @Test func failsWhenFewerRunsThanExpected() {
        let v = Gate0Verdict.evaluate(runs(4), expected: 10)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("4/10") })
    }
}
