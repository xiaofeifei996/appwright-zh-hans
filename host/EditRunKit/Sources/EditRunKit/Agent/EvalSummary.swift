import Foundation

public struct EvalResult: Codable, Equatable, Sendable {
    /// Which of the eval's prompts this run answered (0-based) and which repetition of it (0-based).
    public let promptIndex: Int
    public let repetition: Int
    public let prompt: String
    public let compiled: Bool
    public let buildAttempts: Int
    public let turns: Int
    public let usage: TokenUsage
    public let costUSD: Double?
    /// What the run's priced turns cost. Unlike `costUSD` it stays a figure when one turn was unpriced, so the
    /// budget cap counts it.
    public let knownCostUSD: Double
    public let seconds: Double
    /// The prompt's run folder under `runs/` (holding its `agent.json`), or nil when it couldn't be saved.
    public let runFolder: String?
    /// How the final launch went. `unavailable` when nothing was checked (and for skipped runs).
    public let launch: EvalLaunch
    /// How many times the app was run during the request, including the final check.
    public let runCount: Int
    /// The final screenshot, as a path relative to `runs/` (`<run folder>/<file>`); nil when none was captured.
    public let screenshot: String?
    /// The run never started because the budget cap was reached.
    public let skipped: Bool

    public init(promptIndex: Int = 0, repetition: Int = 0, prompt: String, compiled: Bool, buildAttempts: Int,
                turns: Int, usage: TokenUsage, costUSD: Double?, seconds: Double, runFolder: String? = nil,
                launch: EvalLaunch = .unavailable, runCount: Int = 0, screenshot: String? = nil, skipped: Bool = false,
                knownCostUSD: Double? = nil) {
        self.promptIndex = promptIndex; self.repetition = repetition
        self.prompt = prompt; self.compiled = compiled; self.buildAttempts = buildAttempts
        self.turns = turns; self.usage = usage; self.costUSD = costUSD; self.seconds = seconds
        self.knownCostUSD = knownCostUSD ?? costUSD ?? 0
        self.runFolder = runFolder; self.launch = launch; self.runCount = runCount; self.screenshot = screenshot
        self.skipped = skipped
    }

    /// Passed: it compiled and the app launched and stayed healthy.
    public var passed: Bool { !skipped && compiled && launch == .running }

    /// A run the budget cap stopped before it started.
    public static func skipped(promptIndex: Int, repetition: Int, prompt: String) -> EvalResult {
        EvalResult(promptIndex: promptIndex, repetition: repetition, prompt: prompt, compiled: false, buildAttempts: 0,
                   turns: 0, usage: TokenUsage(), costUSD: nil, seconds: 0, skipped: true)
    }
}

public struct EvalSummary: Codable, Equatable, Sendable {
    /// Runs that happened; skipped ones are in `skippedCount` and in no rate or mean.
    public let count: Int
    public let skippedCount: Int
    public let compiledCount: Int
    public let compileRate: Double
    /// Compiled and launched healthy, over runs that happened.
    public let passCount: Int
    public let passRate: Double
    /// Apps that launched and stayed healthy, over apps that compiled.
    public let launchRate: Double
    public let crashCount: Int
    public let perPrompt: [PromptTally]
    public let meanBuildAttempts: Double
    /// Cost statistics cover only runs with a known price, and are nil when there are none.
    public let meanCostUSD: Double?
    public let medianCostUSD: Double?
    public let medianSeconds: Double

    /// One prompt's passes over the runs of it that happened, across repetitions.
    public struct PromptTally: Codable, Equatable, Sendable {
        public let promptIndex: Int
        public let prompt: String
        public let passed: Int
        public let ran: Int
        public init(promptIndex: Int, prompt: String, passed: Int, ran: Int) {
            self.promptIndex = promptIndex; self.prompt = prompt; self.passed = passed; self.ran = ran
        }
    }

    public static func make(_ all: [EvalResult]) -> EvalSummary {
        let results = all.filter { !$0.skipped }
        let count = results.count
        let compiled = results.filter(\.compiled)
        let launched = compiled.filter { $0.launch == .running }.count
        let passed = results.filter(\.passed).count
        let costs = results.compactMap(\.costUSD)
        return EvalSummary(
            count: count,
            skippedCount: all.count - count,
            compiledCount: compiled.count,
            compileRate: rate(compiled.count, count),
            passCount: passed,
            passRate: rate(passed, count),
            launchRate: rate(launched, compiled.count),
            crashCount: results.filter { $0.launch == .crashed }.count,
            perPrompt: tallies(all),
            meanBuildAttempts: mean(results.map { Double($0.buildAttempts) }) ?? 0,
            meanCostUSD: mean(costs),
            medianCostUSD: median(costs),
            medianSeconds: median(results.map(\.seconds)) ?? 0)
    }

    private static func rate(_ part: Int, _ whole: Int) -> Double { whole == 0 ? 0 : Double(part) / Double(whole) }

    /// In prompt order, including prompts whose every run was skipped (zero runs).
    private static func tallies(_ all: [EvalResult]) -> [PromptTally] {
        Dictionary(grouping: all, by: \.promptIndex).sorted { $0.key < $1.key }.map { index, runs in
            let ran = runs.filter { !$0.skipped }
            return PromptTally(promptIndex: index, prompt: runs[0].prompt, passed: ran.filter(\.passed).count, ran: ran.count)
        }
    }

    private static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
