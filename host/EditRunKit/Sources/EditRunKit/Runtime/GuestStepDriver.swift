import Foundation

/// How one `run` step went. The first four come from the guest (`GuestAct.m`); the rest are the host's.
public enum AgentStepStatus: String, Codable, Equatable, Sendable, CaseIterable {
    case ok, stale, notFound, noEffect
    /// No answer within the step's time; it ends the sequence.
    case timeout
    /// Not attempted: an earlier step timed out, or the app exited or was stopped.
    case notRun
    /// The guest answered with something unreadable or a status it doesn't have.
    case noAnswer

    static let guestStatuses: Set<AgentStepStatus> = [.ok, .stale, .notFound, .noEffect]
}

/// A `shot` step's picture: the PNG the guest drew and what the screenshot pipeline made of it.
public struct StepShot: Equatable, Sendable {
    public let png: Data
    public let processed: ProcessedShot
    public init(png: Data, processed: ProcessedShot) { self.png = png; self.processed = processed }
}

public struct AgentStepResult: Equatable, Sendable {
    public let step: AgentRunStep
    public let status: AgentStepStatus
    /// The guest's tree after the step (`tree.txt` format), unparsed.
    public let tree: String?
    public let shot: StepShot?
    public init(step: AgentRunStep, status: AgentStepStatus, tree: String? = nil, shot: StepShot? = nil) {
        self.step = step; self.status = status; self.tree = tree; self.shot = shot
    }
}

/// Sends the agent's steps to the running guest and collects its answers (P-11), over the capture folder the
/// on-demand screenshot already uses. One fresh random token names the request: the host writes `req-<token>.act`
/// (the steps as JSON), nudges the guest, and waits for each `req-<token>-<i>.json` (and `-<i>.png` for a shot) in turn.
/// An answer that exists before the request is refused, every answer is read confined and size-capped, and cleanup
/// unlinks regular files only.
@MainActor
public final class GuestStepDriver {
    public enum End: Equatable, Sendable {
        /// The app's process went away during the steps.
        case exited
        /// The app's cover closed under the steps (the user stopped the check), Appwright left the foreground, or the
        /// task was cancelled: the same clean stop either way.
        case hidden
    }

    public struct Run: Equatable, Sendable {
        public let results: [AgentStepResult]
        /// Why the sequence stopped early; nil when it ran to the end or a step timed out.
        public let ended: End?
    }

    public static let pollMs = 50
    /// Per step, plus a `wait` step's own time.
    public static let stepTimeoutMs = 2500
    /// The step time one call may use in all.
    public static let totalBudgetMs = 25_000
    /// The guest's tree is at most 4 KB of UTF-8, but JSON may escape each character (`\uXXXX`, 6 bytes for 3).
    static let maxAnswerBytes = 32 * 1024
    static let maxShotBytes = 25 * 1024 * 1024

    private let captureDirectory: URL
    private let processor: any ScreenshotProcessing
    private let makeToken: @Sendable () -> String
    private let trigger: @MainActor (String) -> Void
    private let isAlive: @MainActor () -> Bool
    private let isHidden: @MainActor () -> Bool
    private let tick: @MainActor () async -> Void
    private let now: @MainActor () -> Int

    /// `tick` is one poll interval's sleep and `now` a millisecond clock, both injected so tests run on fake time.
    /// `makeToken` must be unpredictable (a UUID).
    public init(captureDirectory: URL, processor: any ScreenshotProcessing = ImageIOScreenshotProcessor(),
                makeToken: @escaping @Sendable () -> String = { UUID().uuidString },
                trigger: @escaping @MainActor (String) -> Void, isAlive: @escaping @MainActor () -> Bool,
                isHidden: @escaping @MainActor () -> Bool, tick: @escaping @MainActor () async -> Void,
                now: @escaping @MainActor () -> Int) {
        self.captureDirectory = captureDirectory
        self.processor = processor
        self.makeToken = makeToken
        self.trigger = trigger
        self.isAlive = isAlive
        self.isHidden = isHidden
        self.tick = tick
        self.now = now
    }

    /// `stepStarted` hears each step's index as the driver starts waiting for it (the check banner's "step 2 of 5").
    public func run(_ steps: [AgentRunStep], stepStarted: @MainActor (Int) -> Void = { _ in }) async -> Run {
        let skipped = { (from: Int) in steps[from...].map { AgentStepResult(step: $0, status: .notRun) } }
        guard !steps.isEmpty else { return Run(results: [], ended: nil) }
        guard isAlive() else { return Run(results: skipped(0), ended: .exited) }
        guard let location = GuestCaptureLocation.split(captureDirectory: captureDirectory) else {
            return Run(results: skipped(0), ended: nil)
        }
        let names = Names(token: makeToken(), count: steps.count)
        // Nothing may answer before the question: an answer already there was planted, whatever it holds.
        guard !names.all.contains(where: { Self.exists(captureDirectory.appendingPathComponent($0)) }),
              ConfinedFile.createAtomically(under: location.container, path: location.path + [names.request],
                                  contents: Data(AgentRunSteps.actJSON(steps).utf8)) else {
            return Run(results: skipped(0), ended: nil)
        }
        trigger(names.token)

        var results: [AgentStepResult] = []
        var ended: End?
        let start = now()
        for (index, step) in steps.enumerated() {
            stepStarted(index)
            let wait = await awaitAnswer(index: index, step: step, names: names, location: location, sequenceStart: start)
            switch wait {
            case .answered:
                results.append(await read(index: index, step: step, names: names, location: location))
                continue
            case .timedOut:
                results.append(AgentStepResult(step: step, status: .timeout))
            case .ended(let end):
                ended = end
                results.append(AgentStepResult(step: step, status: .notRun))
            }
            results += skipped(index + 1)
            break
        }
        await clean(location, names.all)
        return Run(results: results, ended: ended)
    }

    private enum Wait { case answered, timedOut, ended(End) }

    private func awaitAnswer(index: Int, step: AgentRunStep, names: Names, location: (container: URL, path: [String]),
                             sequenceStart: Int) async -> Wait {
        let stepStart = now()
        let ownTime: Int = if case .wait(let ms) = step { ms } else { 0 }
        let json = captureDirectory.appendingPathComponent(names.answer(index))
        let png = captureDirectory.appendingPathComponent(names.shot(index))
        while true {
            if Self.exists(json), !step.isShot || Self.exists(png) || Self.saysNoShot(location, names.answer(index)) {
                return .answered
            }
            if !isAlive() { return .ended(.exited) }
            // A cancelled task's sleeps return at once, so polling on would spin until the budget ran out.
            if isHidden() || Task.isCancelled { return .ended(.hidden) }
            let current = now()
            if current - stepStart >= Self.stepTimeoutMs + ownTime || current - sequenceStart >= Self.totalBudgetMs {
                return .timedOut
            }
            await tick()
        }
    }

    /// The step's answer, read and checked off the main actor.
    private func read(index: Int, step: AgentRunStep, names: Names, location: (container: URL, path: [String])) async -> AgentStepResult {
        let processor = processor
        let answer = names.answer(index), shotName = names.shot(index)
        return await Task.detached(priority: .userInitiated) { () -> AgentStepResult in
            guard let data = ConfinedFile.read(under: location.container, path: location.path + [answer], maxBytes: Self.maxAnswerBytes),
                  let json = try? JSONValue.parse(data), let raw = json["status"]?.stringValue,
                  let status = AgentStepStatus(rawValue: raw), AgentStepStatus.guestStatuses.contains(status) else {
                return AgentStepResult(step: step, status: .noAnswer)
            }
            let tree = json["tree"]?.stringValue
            var shot: StepShot?
            if step.isShot,
               let png = ConfinedFile.read(under: location.container, path: location.path + [shotName], maxBytes: Self.maxShotBytes),
               let processed = try? processor.process(png: png) {
                shot = StepShot(png: png, processed: processed)
            }
            return AgentStepResult(step: step, status: status, tree: tree, shot: shot)
        }.value
    }

    /// The guest answered a `shot` with `"noShot": true`: it couldn't draw the screen, so no PNG follows.
    private nonisolated static func saysNoShot(_ location: (container: URL, path: [String]), _ answer: String) -> Bool {
        guard let data = ConfinedFile.read(under: location.container, path: location.path + [answer], maxBytes: maxAnswerBytes),
              case .bool(true)? = (try? JSONValue.parse(data))?["noShot"] else { return false }
        return true
    }

    /// A link counts as there (the read refuses it); only a missing name doesn't.
    private nonisolated static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// Best effort, off the main actor: unlinks the files we expect if they are regular files, and nothing else.
    private func clean(_ location: (container: URL, path: [String]), _ names: [String]) async {
        await Task.detached(priority: .utility) {
            for name in names { _ = ConfinedFile.removeRegular(under: location.container, path: location.path + [name]) }
        }.value
    }

    private struct Names {
        let token: String
        let count: Int
        var request: String { "req-\(token).act" }
        func answer(_ index: Int) -> String { "req-\(token)-\(index).json" }
        func shot(_ index: Int) -> String { "req-\(token)-\(index).png" }
        var all: [String] { [request] + (0..<count).flatMap { [answer($0), shot($0)] } }
    }
}
