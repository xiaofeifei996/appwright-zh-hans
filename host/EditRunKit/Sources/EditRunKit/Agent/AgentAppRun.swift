import Foundation

/// How a watched launch of the built app went.
public enum AgentAppRunOutcome: String, Codable, Equatable, Sendable {
    /// Healthy for the whole window.
    case running
    case crashed
    case launchFailed = "launch_failed"
    case stoppedByUser = "stopped_by_user"
    /// The app can't be run here (no certificate, no runtime, no build to run).
    case unavailable
}

/// What the runner asks the host to do for a `run` call or the final check.
public struct AgentAppRunRequest: Equatable, Sendable {
    public var seconds: Int
    /// The runner's own check before it declares success; a healthy app is then left open.
    public var isFinal: Bool
    /// Capture the app's screen shortly before the window ends (the agent's `screenshot: true`).
    public var screenshot: Bool
    /// P-11: what to do in the app once the window has elapsed, in order (at most `AgentRunSteps.maxSteps`).
    public var steps: [AgentRunStep]
    public init(seconds: Int, isFinal: Bool, screenshot: Bool = false, steps: [AgentRunStep] = []) {
        self.seconds = seconds; self.isFinal = isFinal; self.screenshot = screenshot; self.steps = steps
    }
}

/// What the host saw during the watch.
public struct AgentAppRunReport: Equatable, Sendable {
    public var outcome: AgentAppRunOutcome
    public var ranForMs: Int
    public var crash: GuestCrashSummary?
    /// Why a launch failed or the app was unavailable, in plain words.
    public var detail: String?
    public var logTail: String
    /// The app was left running and its cover open (a healthy final check).
    public var leftOpen: Bool
    /// What the guest captured when the request asked for a screenshot; nil when none was asked for or none came back.
    public var shot: CapturedShot?
    /// P-11: how each of the request's steps went, in order.
    public var steps: [AgentStepResult]
    /// P-11: the element tree after the steps (the host's own trailing capture); nil without steps or an answer.
    public var finalTree: String?
    /// P-11: the pictures the steps took, in order: each `shot` step's, then the screen after the steps.
    public var shots: [CapturedShot]
    /// P-11: Logger entries, hangs and the memory peak; nil when the guest wrote none.
    public var diagnostics: GuestDiagnostics?

    public init(outcome: AgentAppRunOutcome, ranForMs: Int = 0, crash: GuestCrashSummary? = nil, detail: String? = nil,
                logTail: String = "", leftOpen: Bool = false, shot: CapturedShot? = nil, steps: [AgentStepResult] = [],
                finalTree: String? = nil, shots: [CapturedShot] = [], diagnostics: GuestDiagnostics? = nil) {
        self.outcome = outcome; self.ranForMs = ranForMs; self.crash = crash; self.detail = detail
        self.logTail = logTail; self.leftOpen = leftOpen; self.shot = shot
        self.steps = steps; self.finalTree = finalTree; self.shots = shots; self.diagnostics = diagnostics
    }
}

/// Runs the built app for the agent and reports back. It must throw `CancellationError` when its task is cancelled.
/// What a run handler throws besides `CancellationError`.
public enum AgentAppRunError: Error, Equatable, Sendable {
    /// This process holds no successful build of the request (it was resumed after a relaunch): build before running.
    case noRequestBuild
}

public typealias AgentRunHandler = @MainActor (AgentAppRunRequest) async throws -> AgentAppRunReport

/// One run, as kept in request summaries and run records.
public struct AgentAppRunSummary: Codable, Equatable, Sendable {
    public var outcome: AgentAppRunOutcome
    public var ranForMs: Int
    public var isFinal: Bool
    public init(outcome: AgentAppRunOutcome, ranForMs: Int, isFinal: Bool) {
        self.outcome = outcome; self.ranForMs = ranForMs; self.isFinal = isFinal
    }
    private enum CodingKeys: String, CodingKey { case outcome, ranForMs, isFinal = "final" }

    /// An outcome and whether it was the final check: what a run is compared by when its duration is noise.
    public struct Shape: Equatable, Sendable, CustomStringConvertible {
        public let outcome: AgentAppRunOutcome
        public let isFinal: Bool
        public init(_ outcome: AgentAppRunOutcome, _ isFinal: Bool) { self.outcome = outcome; self.isFinal = isFinal }
        public var description: String { "\(outcome.rawValue)\(isFinal ? " (final)" : "")" }
    }

    /// The runs a log recorded, or nil when there were none (so records without runs encode as before).
    public static func summaries(in log: [AgentLogEntry]) -> [AgentAppRunSummary]? {
        let runs = log.compactMap { entry -> AgentAppRunSummary? in
            guard case .ranApp(let outcome, let ranForMs, let final, _, _, _, _, _, _, _) = entry.kind else { return nil }
            return AgentAppRunSummary(outcome: outcome, ranForMs: ranForMs, isFinal: final)
        }
        return runs.isEmpty ? nil : runs
    }
}

/// The text the model reads for a run, and the messages around it.
public enum AgentAppRunResultText {
    public static let buildFirst = "Build first: run needs a successful build of the current files."
    public static let unavailableHere = "Running isn't available here."
    /// The reason given when the user ended the check (Stop Check, or the app was stopped under it).
    public static let userStopped = "The user stopped the app before the check finished. Don't run it again just to retry: carry on with the request, and run again only when you have changed something worth checking."
    public static func capReached(_ runs: Int) -> String {
        "You've run the app \(runs) times in this request. Stop running and summarise."
    }

    public static func text(_ report: AgentAppRunReport) -> String {
        var lines = ["outcome: \(report.outcome.rawValue)", "ranForMs: \(report.ranForMs)"]
        if let crash = report.crash {
            lines.append("reason: \(crash.reasonLine)")
            if !crash.frames.isEmpty {
                lines.append("frames:")
                lines.append(contentsOf: crash.frames.prefix(GuestCrashReport.summaryFrames))
            }
        } else if let detail = report.detail {
            lines.append("reason: \(detail)")
        } else if report.outcome == .stoppedByUser {
            lines.append("reason: \(userStopped)")
        }
        lines.append("log (last \(GuestLogTail.maxLines) lines):")
        lines.append(report.logTail.isEmpty ? "(no output)" : report.logTail)
        if let diagnostics = report.diagnostics { lines.append(logsSection(diagnostics)) }
        if let steps = stepsSection(report) { lines.append(steps) }
        return lines.joined(separator: "\n")
    }

    /// Fed back after the runner's own check found a crash.
    public static func finalCheckCrashed(_ report: AgentAppRunReport) -> String {
        "Final check (you ended without running the app): \(text(report))\nFix the cause, rebuild, then run again."
    }

    /// Fed back when the agent ends after a crashed run without fixing it.
    public static func unfixedCrash(_ report: AgentAppRunReport?) -> String {
        let detail = report.map { ": \(text($0))" } ?? "."
        return "The app crashed on your last run and you haven't fixed it\(detail)\nFix the cause, rebuild, then run again."
    }
}
