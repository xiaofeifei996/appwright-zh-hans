import Foundation
import Observation
import AgentActivityModel

/// Keeps an agent request alive and visible while the user is away: one continued-processing task per stretch of
/// work, a Live Activity, and notifications for the moments that need the user. It is also the runner's foreground
/// gate, so `run` and the final check wait until the app is open on the project's agent sheet.
///
/// A coordinator serves a project across requests, but nothing here depends on that: the number in each task
/// identifier comes from an `AgentSubmissionCounter`, whose live default is one process-wide instance, so identifiers
/// never repeat across coordinators or requests (the system can register each one once per process).
///
/// Feed it with `requestStarted()` (foreground, when the user sends), `observe(_:)` (the request's runner),
/// `lifecycleChanged()` and `sheetVisibilityChanged(_:)`.
@MainActor
public final class AgentBackgroundCoordinator: AgentForegroundGate {
    public static let notificationsRequestedKey = "agent.notificationsRequested"
    public static let backgroundUnavailableNote = "Background not available"
    public static let backgroundGrantedNote = "Background task granted"
    public static let backgroundExpiredNote = "Background task expired"

    private enum Pause: Equatable {
        case asking(questions: Int, approving: String?)
        case gate(AgentPauseReason)
    }

    private let projectID: UUID
    private let attributes: AgentActivityAttributes
    private let policy: AgentNotificationPolicy
    private let identifierPrefix: String
    private let bundleIdentifier: String?
    private let turnCap: Int
    private let indeterminateDuringBuilds: Bool
    private let scheduler: any ContinuedProcessingScheduling
    private let presenter: any AgentActivityPresenting
    private let notifier: any AgentNotifying
    private let lifecycle: any AppLifecycleObserving
    private let defaults: UserDefaults
    private let counter: AgentSubmissionCounter
    private let work: any BackgroundWorkAsserting
    private let now: () -> Date
    private let schedule: ActivityUpdateCoalescer.Scheduler
    private let cancelRequest: @MainActor (AgentCancelReason) -> Void
    private let log: @MainActor (String) -> Void
    private let availabilityChanged: @MainActor (BackgroundAvailability) -> Void

    /// What the last submission found out. Changes are also reported through `availabilityChanged`.
    public private(set) var backgroundAvailability = BackgroundAvailability.unknown {
        didSet { if backgroundAvailability != oldValue { availabilityChanged(backgroundAvailability) } }
    }

    private var sheetVisible = true
    /// When the app last left the foreground, for `wasAway(since:)`.
    private var lastAwayAt: Date?
    private var requestActive = false
    private var pause: Pause?
    /// The task was completed and the notification handled for the current pause.
    private var pausedOut = false

    private var currentSubmission: Int?
    private var task: (any ContinuedTaskHandle)?
    private var isSubmitting = false
    /// Bumped whenever a task in flight stops being wanted, so a submission that lands late is completed at once.
    private var generation = 0
    private var lastTaskLine: String?
    /// Background time held while work is still owed after the request stopped needing the app.
    private var assertions: [any BackgroundWorkAssertion] = []
    private var cancelTick: ActivityUpdateCoalescer.Cancel?

    private var progress: BackgroundProgressModel
    private var coalescer: ActivityUpdateCoalescer?
    private var activityStarted = false
    private var lastBuild: BuildBadge?
    private var seenBuilds = 0
    private var buildStartedAt: Date?

    private var observed: AgentRunner?
    /// Which `observe` call a runner-change callback belongs to; a callback from an earlier request does nothing.
    private var trackToken = UUID()
    private var waiter: (token: UUID, continuation: CheckedContinuation<Void, any Error>)?
    /// A foreground expiry means background running wasn't available; the next trip to the background may try once more.
    private var retryOnBackground = false
    private var retriesLeft = 1

    /// `cancelRequest` is how an expiry cancels the running request (the chat's `cancel(reason:)`); `log` takes the
    /// notes the user never sees but a bug report needs, such as "Background not available"; `availabilityChanged`
    /// hears when a submission finds out whether background runs work on this install.
    public init(projectID: UUID, projectName: String, symbol: String, tintHex: String,
                scheduler: any ContinuedProcessingScheduling, presenter: any AgentActivityPresenting,
                notifier: any AgentNotifying, lifecycle: any AppLifecycleObserving,
                defaults: UserDefaults = .standard, submissionCounter: AgentSubmissionCounter = .shared,
                work: any BackgroundWorkAsserting = NoBackgroundWork(),
                now: @escaping () -> Date = Date.init,
                schedule: @escaping ActivityUpdateCoalescer.Scheduler,
                bundleIdentifier: String? = Bundle.main.bundleIdentifier,
                turnCap: Int = AgentRunner.Caps().maxTurns, indeterminateDuringBuilds: Bool = false,
                cancelRequest: @escaping @MainActor (AgentCancelReason) -> Void,
                log: @escaping @MainActor (String) -> Void = { _ in },
                availabilityChanged: @escaping @MainActor (BackgroundAvailability) -> Void = { _ in }) {
        self.projectID = projectID
        self.work = work
        self.attributes = AgentActivityAttributes(projectID: projectID.uuidString, projectName: Self.shortened(projectName),
                                                  symbol: symbol, tintHex: tintHex)
        self.policy = AgentNotificationPolicy(projectID: projectID, projectName: projectName)
        self.scheduler = scheduler; self.presenter = presenter; self.notifier = notifier; self.lifecycle = lifecycle
        self.defaults = defaults; self.counter = submissionCounter; self.now = now; self.schedule = schedule; self.bundleIdentifier = bundleIdentifier
        self.identifierPrefix = BackgroundIdentifiers.prefix(bundleID: bundleIdentifier)
        self.turnCap = turnCap; self.indeterminateDuringBuilds = indeterminateDuringBuilds
        self.cancelRequest = cancelRequest; self.log = log; self.availabilityChanged = availabilityChanged
        self.progress = BackgroundProgressModel(turnCap: turnCap, indeterminateDuringBuilds: indeterminateDuringBuilds)
    }

    /// The activity payload is capped at 4 KB, and a very long name would crowd out the rest of it.
    static let maxProjectNameLength = 64
    /// The task's progress moves once a second while it runs.
    static let tickInterval: TimeInterval = 1

    private static func shortened(_ name: String) -> String {
        name.count <= maxProjectNameLength ? name : String(name.prefix(maxProjectNameLength - 1)) + "…"
    }

    // MARK: Request lifecycle

    /// A request is starting, in the foreground because the user just sent it (or resumed it).
    public func requestStarted() async {
        requestActive = true
        retryOnBackground = false; retriesLeft = 1
        pause = nil; pausedOut = false
        progress = BackgroundProgressModel(turnCap: turnCap, indeterminateDuringBuilds: indeterminateDuringBuilds)
        lastBuild = nil; seenBuilds = 0; buildStartedAt = nil; lastTaskLine = nil
        requestNotificationPermissionOnce()
        startActivity()
        await ensureTask()
    }

    /// The request ended without a runner finishing it (it failed before the run started, or was cancelled before one
    /// existed): end the Live Activity as stopped and complete the task. Does nothing once the request is over.
    public func requestAbandoned() {
        guard requestActive else { return }
        requestActive = false
        generation += 1
        pause = nil; pausedOut = false; observed = nil
        trackToken = UUID()
        if let waiting = waiter { waiter = nil; waiting.continuation.resume(throwing: CancellationError()) }
        assertions.append(work.begin("agent-abandoned"))
        coalescer?.submit(AgentActivityState(phase: .stopped, turnsUsed: 0, turnCap: turnCap, lastBuild: lastBuild,
                                             line: AgentActivityMapping.truncated("Stopped")))
        settle(detachTask(), success: false)
    }

    /// Follows the request's runner until it finishes.
    public func observe(_ runner: AgentRunner) {
        observed = runner
        trackToken = UUID()
        track(trackToken)
    }

    /// One more unit of progress inside the current turn: a coalesced stream delta or a build phase.
    public func tick() {
        progress = progress.ticked()
        reportProgress(isBuilding: observedIsBuilding)
    }

    public func lifecycleChanged() {
        if lifecycle.isForeground { resumeWaiterIfReady(); return }
        lastAwayAt = now()
        pauseIfBackgrounded()
        retryTaskInBackground()
    }

    public func sheetVisibilityChanged(_ visible: Bool) {
        sheetVisible = visible
        resumeWaiterIfReady()
    }

    // MARK: Foreground gate

    private var isReady: Bool { lifecycle.isForeground && sheetVisible }

    public func wasAway(since: Date) -> Bool {
        !lifecycle.isForeground || (lastAwayAt.map { $0 >= since } ?? false)
    }

    public func waitUntilReady(for reason: AgentPauseReason) async throws {
        try Task.checkCancellation()
        guard !isReady else { return }
        enterPause(.gate(reason))
        do {
            while !isReady {
                try Task.checkCancellation()
                // The cancellation reaches the main actor in a later task; the token keeps it from ending a later wait.
                let token = UUID()
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { waiter = (token, $0) }
                } onCancel: {
                    Task { @MainActor [weak self] in self?.cancelWaiter(token) }
                }
            }
        } catch {
            exitPause()
            throw error
        }
        exitPause()
        await ensureTask()
    }

    private func resumeWaiterIfReady() {
        guard isReady, let waiting = waiter else { return }
        waiter = nil
        waiting.continuation.resume()
    }

    private func cancelWaiter(_ token: UUID) {
        guard let waiting = waiter, waiting.token == token else { return }
        waiter = nil
        waiting.continuation.resume(throwing: CancellationError())
    }

    // MARK: Pausing

    private func enterPause(_ next: Pause) {
        guard pause != next else { return }
        pause = next; pausedOut = false
        // Away, the pause goes out through `pauseIfBackgrounded`, in order with the notification and the task's end.
        if lifecycle.isForeground { publish() } else { pauseIfBackgrounded() }
    }

    private func exitPause() {
        guard pause != nil else { return }
        pause = nil; pausedOut = false
        publish()
        if task != nil, cancelTick == nil { scheduleTick() }
    }

    /// The user left while the request waits for them: the task has nothing left to do, so it completes (a task that
    /// stops moving is the system's first candidate to kill), and the notification says why.
    private func pauseIfBackgrounded() {
        guard let pause, !pausedOut, !lifecycle.isForeground, requestActive else { return }
        pausedOut = true
        generation += 1
        // The app is on its way out, so the rest is owed under background time: tell the user, show the state, and only
        // then let go of the task (completing it first would let the system suspend the process mid-way).
        assertions.append(work.begin("agent-pause"))
        switch pause {
        case .asking(let count, let domain): notify(domain.map { .networkApproval(domain: $0) } ?? .question(count: count))
        case .gate(let reason): notify(reason == .network ? .connectionLost : .readyToTest)
        }
        coalescer?.submitNow(currentState())
        settle(detachTask(), success: true)
    }

    // MARK: Observing the runner

    private func track(_ token: UUID) {
        guard token == trackToken, let runner = observed else { return }
        withObservationTracking {
            _ = runner.phase; _ = runner.turns; _ = runner.log.count
        } onChange: { [weak self] in
            Task { @MainActor in self?.track(token) }
        }
        sync(runner)
    }

    private var observedIsBuilding: Bool {
        if case .building? = observed?.phase { true } else { false }
    }

    private func sync(_ runner: AgentRunner) {
        guard requestActive else { return }
        noteBuilds(in: runner)
        switch runner.phase {
        case .thinking(let turn):
            progress = progress.startingTurn(turn)
            leaveAskIfAnswered()
        case .asking(let batch):
            enterPause(.asking(questions: batch.questions.count, approving: batch.approval?.domain))
        case .paused, .finished: break
        case .idle, .tool, .building, .runningApp:
            leaveAskIfAnswered()
        }
        if case .finished(let outcome) = runner.phase {
            finish(outcome, runner)
            observed = nil
            return
        }
        publish()
    }

    /// The user's answer arrived, so the request is running again and needs a task again.
    private func leaveAskIfAnswered() {
        guard case .asking? = pause else { return }
        exitPause()
        Task { await ensureTask() }
    }

    private func noteBuilds(in runner: AgentRunner) {
        if case .building = runner.phase, buildStartedAt == nil { buildStartedAt = now() }
        let builds = runner.log.compactMap { entry -> Bool? in
            if case .build(let succeeded, _, _) = entry.kind { succeeded } else { nil }
        }
        guard builds.count > seenBuilds, let succeeded = builds.last else { return }
        seenBuilds = builds.count
        let seconds = buildStartedAt.map { max(0, Int(now().timeIntervalSince($0))) } ?? 0
        buildStartedAt = nil
        lastBuild = BuildBadge(succeeded: succeeded, seconds: seconds)
    }

    private func finish(_ outcome: AgentRunner.Outcome, _ runner: AgentRunner) {
        requestActive = false
        generation += 1
        pause = nil; pausedOut = false
        trackToken = UUID()
        let succeeded: Bool = switch outcome { case .succeeded, .answered: true; default: false }
        assertions.append(work.begin("agent-finish"))
        switch outcome {
        case .succeeded, .answered: notify(.done(summary: Self.summary(of: runner)))
        case .cancelled: notify(.cancelled)
        default:
            let (label, detail) = runner.outcomeDescription
            notify(.failed(reason: detail ?? label))
        }
        publish(runner: runner)
        settle(detachTask(), success: succeeded)
    }

    private static func summary(of runner: AgentRunner) -> String {
        guard let message = runner.messages.last(where: { $0.role == .assistant }) else { return "" }
        return message.content.compactMap { block -> String? in
            if case .text(let text) = block { text } else { nil }
        }.joined(separator: "\n")
    }

    // MARK: Continued-processing task

    private func identifier(_ number: Int) -> String { "\(identifierPrefix)\(projectID.uuidString.lowercased()).\(number)" }

    private func ensureTask(allowingBackground: Bool = false) async {
        guard requestActive, task == nil, !isSubmitting, allowingBackground || lifecycle.isForeground, pause == nil else { return }
        isSubmitting = true
        let number = counter.next()
        let wanted = generation
        currentSubmission = number
        let id = identifier(number)
        let state = currentState()
        do {
            let handle = try await scheduler.submit(id: id, title: attributes.projectName, subtitle: state.line,
                                                    onExpire: { [weak self] in self?.expired(number) })
            isSubmitting = false
            backgroundAvailability = .available
            guard requestActive, wanted == generation, currentSubmission == number else {
                handle.complete(success: true)
                // The request may need a task after all (the pause that made this one unwanted has ended).
                if requestActive, pause == nil { await ensureTask() }
                return
            }
            task = handle
            log(Self.backgroundGrantedNote)
            lastTaskLine = nil
            reportProgress(isBuilding: observedIsBuilding)
            scheduleTick()
        } catch {
            isSubmitting = false
            currentSubmission = nil
            if (error as? any BackgroundTaskRefusal)?.refusedRegistration == true { backgroundAvailability = .registrationRefused }
            log(BackgroundDiagnostics.refusalLine(error: error, identifier: id, bundleID: bundleIdentifier,
                                                  isForeground: lifecycle.isForeground))
        }
    }

    /// The system ended the task while the app was open, so there is none now. The app is only just leaving, which is
    /// when the system may still take a submission: try once more (once per request).
    private func retryTaskInBackground() {
        guard retryOnBackground, retriesLeft > 0, requestActive, pause == nil, task == nil, !isSubmitting else { return }
        retryOnBackground = false
        retriesLeft -= 1
        Task { await ensureTask(allowingBackground: true) }
    }

    /// Lets go of the task in the coordinator's own state at once (so a new one can be submitted); the task itself is
    /// completed by `settle`, after the owed work is delivered.
    private func detachTask() -> (any ContinuedTaskHandle)? {
        cancelTick?(); cancelTick = nil
        let finished = task
        task = nil
        currentSubmission = nil
        return finished
    }

    /// Waits for the activity updates to reach the system, then completes the task and releases the background time
    /// held for it (and for an expiry that is being wound down).
    private func settle(_ finished: (any ContinuedTaskHandle)?, success: Bool) {
        let held = assertions
        assertions = []
        Task { @MainActor [presenter] in
            await presenter.flush()
            finished?.complete(success: success)
            held.forEach { $0.end() }
        }
    }

    private func scheduleTick() {
        cancelTick?()
        cancelTick = schedule(Self.tickInterval) { [weak self] in self?.secondPassed() }
    }

    private func secondPassed() {
        cancelTick = nil
        guard task != nil, pause == nil, requestActive else { return }
        progress = progress.ticked()
        reportProgress(isBuilding: observedIsBuilding)
        scheduleTick()
    }

    /// An expired task is already over. While the app is open that only means background running isn't available
    /// (a refused `.fail` submission can arrive this way); while it is away, the request is cancelled like the user's
    /// Cancel.
    private func expired(_ number: Int) {
        guard number == currentSubmission else { return }
        _ = detachTask()
        log(Self.backgroundExpiredNote + (lifecycle.isForeground ? " (app open)" : " (app away)"))
        if lifecycle.isForeground {
            log(BackgroundDiagnostics.line(detail: "task expired", identifier: identifier(number), bundleID: bundleIdentifier, isForeground: true))
            retryOnBackground = true
            return
        }
        // The system gives a few seconds after expiry; the cancel, the saved thread and the "stopped" activity end all
        // happen after this returns, so hold background time until `finish` has delivered them.
        assertions.append(work.begin("agent-expiry"))
        cancelRequest(.backgroundExpired)
    }

    private func reportProgress(isBuilding: Bool) {
        guard let task else { return }
        switch progress.reading(isBuilding: isBuilding) {
        case .determinate(let completed, let total): task.setProgress(completed: completed, total: total)
        case .indeterminate: task.setProgress(completed: 0, total: -1)
        }
    }

    // MARK: Live Activity and notifications

    private func currentState(runner: AgentRunner? = nil) -> AgentActivityState {
        let runner = runner ?? observed
        let gate: AgentActivityPause? = if case .gate(let reason)? = pause {
            switch reason { case .run: .run; case .finalCheck: .finalCheck; case .network: .network }
        } else { nil }
        return AgentActivityMapping.state(
            runnerPhase: runner?.phase ?? .idle, turns: runner?.turns ?? 0, caps: runner?.caps ?? .init(maxTurns: turnCap),
            lastBuild: lastBuild, pause: gate, log: runner?.log ?? [])
    }

    private func startActivity() {
        let state = currentState()
        coalescer = ActivityUpdateCoalescer(now: now, schedule: schedule) { [weak self] state in
            guard let self, self.activityStarted else { return }
            if ActivityUpdateCoalescer.isTerminal(state.phase) { self.presenter.end(state) } else { self.presenter.update(state) }
        }
        activityStarted = presenter.start(attributes, state: state)
    }

    private func publish(runner: AgentRunner? = nil) {
        let state = currentState(runner: runner)
        coalescer?.submit(state)
        guard let task else { return }
        if state.line != lastTaskLine {
            lastTaskLine = state.line
            task.update(title: attributes.projectName, subtitle: state.line)
        }
        // Reported on every change, not only when the line does: a task that stops moving is the system's first to kill.
        reportProgress(isBuilding: observedIsBuilding)
    }

    private func notify(_ event: AgentNotificationEvent) {
        guard let notification = policy.decide(event, appIsForeground: lifecycle.isForeground) else { return }
        notifier.post(notification)
    }

    private func requestNotificationPermissionOnce() {
        guard !defaults.bool(forKey: Self.notificationsRequestedKey) else { return }
        defaults.set(true, forKey: Self.notificationsRequestedKey)
        notifier.requestAuthorization()
    }
}
