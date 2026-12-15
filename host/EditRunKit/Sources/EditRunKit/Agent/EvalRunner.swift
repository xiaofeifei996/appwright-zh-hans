import Foundation
import Observation

/// Runs the eval prompts one after another (all of them, then again for each repetition), each in a fresh project, and
/// records a result per run. Each run is a real chat: the agent can run the app, and its final check launches it.
/// Eval runs never hand off to LiveContainer: app switches would spoil the timings.
@MainActor @Observable
public final class EvalRunner {
    public enum State: Equatable, Sendable {
        case idle
        case running(prompt: Int, repetition: Int)
        case finished(Ending)
    }

    public enum Ending: Equatable, Sendable {
        case completed
        /// Stop was tapped; the prompts after the current one never ran.
        case cancelled
        /// Anthropic rejected the key. Every later prompt would fail the same way, so the eval stops.
        case needsKey
        /// Spending reached the budget cap; the runs after it are recorded as skipped. The run that crosses the cap
        /// finishes, so the total can overshoot by up to one run.
        case stoppedByBudget
    }

    public static let maxNameLength = 38
    public static let repetitionRange = 1...3

    public let prompts: [String]
    public let repetitions: Int
    public let budgetUSD: Double
    public private(set) var state = State.idle
    public private(set) var results: [EvalResult] = []
    /// The run in progress, for live status.
    public private(set) var current: AgentRunner?
    /// Stop was tapped; the run ends after the current prompt.
    public private(set) var isStopRequested = false

    public var summary: EvalSummary { EvalSummary.make(results) }
    public var isRunning: Bool { if case .running = state { true } else { false } }
    public var totalRuns: Int { prompts.count * repetitions }
    /// What the runs so far cost. A run with one unpriced turn still counts its priced turns, so the cap can't fail open.
    public var spentUSD: Double { results.map(\.knownCostUSD).reduce(0, +) }

    @ObservationIgnored private let store: ProjectStore
    @ObservationIgnored private let model: AgentModel
    @ObservationIgnored private let makeBackend: @MainActor (Int) -> any AgentBackend
    @ObservationIgnored private let builder: any AgentBuilding
    @ObservationIgnored private let isKnownSymbol: @Sendable (String) -> Bool
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let reference: AgentReference?
    @ObservationIgnored private let makeRunApp: (@MainActor (any AgentBuilding, @escaping @MainActor () -> URL?) -> AgentRunHandler?)?
    @ObservationIgnored private let prepareRun: @MainActor (Int, Project) -> URL?
    @ObservationIgnored private let onRunFinished: @MainActor (Int, Project, AgentRunRecord) -> String?

    /// Why an eval can't start on `model`, or nil. The budget cap needs prices to count spend.
    public nonisolated static func cantRunReason(_ model: AgentModel?) -> String? {
        guard let model else { return "Choose a model first." }
        return model.prices == nil ? ModelPickerModel.unpricedReason : nil
    }

    /// `makeBackend` gets the prompt's index. `makeRunApp` is the chat's app runner (nil: runs can't launch the app).
    /// `prepareRun` creates the run's folder before the run, so screenshots have somewhere to land, and returns it.
    /// `onRunFinished` is where the host writes that run's `agent.json`; it returns the run's folder name (nil if
    /// saving failed), which is kept on the result. `repetitions` is clamped to 1–3.
    public init(prompts: [String], store: ProjectStore, model: AgentModel, repetitions: Int = 1, budgetUSD: Double = .infinity,
                makeBackend: @escaping @MainActor (Int) -> any AgentBackend, builder: any AgentBuilding,
                isKnownSymbol: @escaping @Sendable (String) -> Bool,
                clock: @escaping () -> Date = Date.init,
                reference: AgentReference? = nil,
                makeRunApp: (@MainActor (any AgentBuilding, @escaping @MainActor () -> URL?) -> AgentRunHandler?)? = nil,
                prepareRun: @escaping @MainActor (Int, Project) -> URL? = { _, _ in nil },
                onRunFinished: @escaping @MainActor (Int, Project, AgentRunRecord) -> String?) {
        self.prompts = prompts; self.store = store; self.model = model; self.makeBackend = makeBackend
        self.repetitions = min(max(repetitions, Self.repetitionRange.lowerBound), Self.repetitionRange.upperBound)
        self.budgetUSD = budgetUSD
        self.builder = builder; self.clock = clock; self.reference = reference; self.makeRunApp = makeRunApp
        self.prepareRun = prepareRun; self.onRunFinished = onRunFinished
        self.isKnownSymbol = isKnownSymbol
    }

    /// Runs every prompt in order, then again for each repetition (so a budget stop still covers every prompt once).
    /// A runner performs one eval; later calls return at once.
    public func run() async {
        guard state == .idle else { return }
        var ending = Ending.completed
        let plan = (0..<repetitions).flatMap { rep in prompts.indices.map { (prompt: $0, repetition: rep) } }
        for (position, step) in plan.enumerated() {
            if isStopRequested { ending = .cancelled; break }
            if spentUSD >= budgetUSD {
                results += plan[position...].map { .skipped(promptIndex: $0.prompt, repetition: $0.repetition, prompt: prompts[$0.prompt]) }
                ending = .stoppedByBudget
                break
            }
            state = .running(prompt: step.prompt, repetition: step.repetition)
            if [.needsKey, .missingKey].contains(await runOne(index: step.prompt, repetition: step.repetition)) { ending = .needsKey; break }
        }
        current = nil
        state = .finished(ending)
    }

    /// Lets the current prompt finish, then stops.
    public func cancel() { isStopRequested = true }

    /// Returns the run's outcome, or nil when its project couldn't be created.
    private func runOne(index: Int, repetition: Int) async -> AgentRunner.Outcome? {
        let prompt = prompts[index]
        let name = Self.projectName(index: index, prompt: prompt, existing: store.list().projects.map(\.name))
        let project: Project
        do {
            project = try store.create(name: name)
        } catch {
            results.append(EvalResult(promptIndex: index, repetition: repetition, prompt: prompt, compiled: false,
                                      buildAttempts: 0, turns: 0, usage: TokenUsage(), costUSD: 0, seconds: 0))
            return nil
        }
        let folder = prepareRun(index, project)
        let inner = makeRunApp?(builder, { folder })
        let runner = AgentRunner(backend: makeBackend(index),
                                 executor: ProjectToolExecutor(store: store, projectID: project.id, builder: builder, isKnownSymbol: isKnownSymbol),
                                 model: model, clock: clock, runApp: inner.map(Self.withFinalScreenshot), reference: reference)
        current = runner
        await runner.run(prompt: prompt)
        let compiled = if case .succeeded = runner.outcome { true } else { false }
        let report = runner.lastRunReport
        var shot = Self.finalShot(report)
        if shot == nil, compiled { shot = await captureOnly(inner) }
        let recordFolder = onRunFinished(index, project, runner.makeRecord())
        results.append(EvalResult(promptIndex: index, repetition: repetition, prompt: prompt, compiled: compiled,
                                  buildAttempts: runner.builds, turns: runner.turns, usage: runner.usage,
                                  costUSD: runner.costUSD, seconds: runner.wallTimeSeconds, runFolder: recordFolder,
                                  launch: EvalLaunch.classify(report, hangThresholdMs: EvalLaunch.hangThresholdMs),
                                  runCount: runner.runs, screenshot: shot?.file,
                                  knownCostUSD: runner.knownCostUSD))
        return runner.outcome
    }

    /// The final check asks for a screenshot, so a healthy run ends with a picture to judge.
    private static func withFinalScreenshot(_ handler: @escaping AgentRunHandler) -> AgentRunHandler {
        { request in
            var request = request
            if request.isFinal { request.screenshot = true }
            return try await handler(request)
        }
    }

    /// A run whose last report has no picture (the agent's own run didn't ask for one) gets one eval-only capture:
    /// a plain run, no API cost. It never changes the launch verdict, which stays the agent's last report.
    private func captureOnly(_ handler: AgentRunHandler?) async -> CapturedShot? {
        guard let handler else { return nil }
        let request = AgentAppRunRequest(seconds: AgentRunner.finalCheckSeconds, isFinal: false, screenshot: true)
        return Self.finalShot(try? await handler(request))
    }

    /// The last picture the report holds (the screen after steps, else the plain capture), skipping blank ones.
    private static func finalShot(_ report: AgentAppRunReport?) -> CapturedShot? {
        guard let report else { return nil }
        return ([report.shot].compactMap { $0 } + report.shots).last { !$0.blank && !$0.file.isEmpty }
    }

    /// "Eval 01 Counter App", unique among `existing`.
    public static func projectName(index: Int, prompt: String, existing: [String]) -> String {
        let prefix = String(format: "Eval %02d ", index + 1)
        let base = prefix + AgentProjectName.derive(prompt, existing: [])
        let taken = Set(existing.map { $0.lowercased() })
        if !taken.contains(base.lowercased()) { return base }
        for n in 2... {
            let suffix = " \(n)"
            let candidate = String(base.prefix(maxNameLength - suffix.count)).trimmingCharacters(in: .whitespaces) + suffix
            if !taken.contains(candidate.lowercased()) { return candidate }
        }
        fatalError("unreachable")
    }
}
