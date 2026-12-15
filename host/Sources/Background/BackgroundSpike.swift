import AgentActivityModel
import EditRunKit
import Foundation
import Observation
import UIKit
import UserNotifications

/// Phase 0 device spike (prototype, no unit tests): runs a scripted agent request through the real build
/// pipeline while a `BGContinuedProcessingTask` and a Live Activity mirror it, and records what the system did.
/// No API key is read or used; the only network traffic is a keyless GET per turn.
@MainActor @Observable
final class BackgroundSpike {
    struct Options {
        var rounds = 10
        var turnDelay: Duration = .seconds(8)
        /// Add one progress unit per second inside long phases (otherwise the spec's per-turn model).
        var tickMode = false
    }

    private(set) var isRunning = false
    private(set) var status = ""
    private(set) var lastSummary: String?

    private let env: EditorEnvironment
    private var submissionCount = 0
    private static let pollInterval: Duration = .milliseconds(500)
    private static let unitsPerTurn: Int64 = 100

    init(env: EditorEnvironment) {
        self.env = env
        lastSummary = BackgroundSpikeLog.lastRunDescription(runsRoot: env.documents.appendingPathComponent("runs"))
    }

    func start(_ options: Options) {
        guard !isRunning else { return }
        isRunning = true
        Task { await run(options); isRunning = false }
    }

    // MARK: Run

    private func run(_ options: Options) async {
        guard #available(iOS 26.0, *) else { status = "Needs iOS 26"; return }
        guard let model = env.builder as? ProjectBuildModel else { status = "Builder isn't the real pipeline"; return }
        let folder = env.documents.appendingPathComponent("runs").appendingPathComponent("\(Self.stamp())-bgspike")
        let log = BackgroundSpikeLog(folder: folder)
        let activity = LiveActivityController { log.record(.activityUpdate, detail: $0.line) }
        status = "Running…"
        do {
            let settings = AgentSettings.demo(key: "spike")  // in-memory dummy; never the Keychain or the API
            let backend = DelayingBackend(inner: ScriptedBackend(BackgroundSpikeScript.steps(rounds: options.rounds)),
                                          delay: options.turnDelay, log: log)
            let kit = AgentKit(makeBackend: { _, _ in backend },
                               makeBuilder: { TimingBuilder(inner: AgentBuildAdapter(model: model), log: log) },
                               launch: {}, runsRoot: folder,
                               caps: AgentRunner.Caps(maxTurns: options.rounds + 5))
            let project = try env.store.create(name: "BG Spike \(Self.stamp())")
            let session = kit.makeChat(project: project, store: env.store, settings: settings)
            let cap = options.rounds + 5
            let attributes = AgentActivityAttributes(projectID: project.id.uuidString, projectName: "Background spike",
                                                     symbol: "hammer.fill", tintHex: "#FF9500")

            requestNotifications(log)  // the permission prompt must not block the run
            let refusal = activity.start(attributes, state: AgentActivityState(phase: .thinking, turnsUsed: 0, turnCap: cap, line: "Starting"))
            log.record(.activityStart, detail: "enabled=\(activity.areActivitiesEnabled) \(refusal.map { "refused: \($0)" } ?? "started")")

            var task = await submit(projectID: project.id, log: log, subtitle: "Starting")
            try await drive(session, prompt: BackgroundSpikeScript.prompts[0], cap: cap, options: options,
                            task: task, activity: activity, log: log)

            // Pause: the request can't show the app in the background, so wait for the user to come back.
            // Activity and notification go out first: completing the task ends the background time.
            await activity.updateNow(AgentActivityState(phase: .readyToTest, turnsUsed: session.chat.currentRunner?.turns ?? 0, turnCap: cap, line: "Ready to test"))
            await notifyReadyToTest(log)
            task?.complete(success: true)
            log.record(.taskCompleted, detail: "pause")
            status = "Ready to test: return to the app"
            if log.appState == .background { await waitForForeground(log) } else { try? await Task.sleep(for: .seconds(3)) }

            task = await submit(projectID: project.id, log: log, subtitle: "Resuming")
            try await drive(session, prompt: BackgroundSpikeScript.prompts[1], cap: cap, options: options,
                            task: task, activity: activity, log: log)
            task?.complete(success: true)
            log.record(.taskCompleted, detail: "done")
            await activity.end(AgentActivityState(phase: .done, turnsUsed: session.chat.currentRunner?.turns ?? 0, turnCap: cap, line: "Done"))
            log.record(.activityEnd)
        } catch {
            log.record(.activityEnd, detail: "error \(error)")
            await activity.end(AgentActivityState(phase: .failed, turnsUsed: 0, turnCap: 0, line: "Failed"))
        }
        log.record(.finish)
        let summary = log.writeSummary()
        status = "Finished"
        lastSummary = BackgroundSpikeLog.lastRunDescription(runsRoot: env.documents.appendingPathComponent("runs"))
            ?? "bg \(Int(summary.bgSurvivalSeconds)) s"
    }

    @available(iOS 26.0, *)
    private func submit(projectID: UUID, log: BackgroundSpikeLog, subtitle: String) async -> ContinuedProcessingHandle? {
        submissionCount += 1
        let id = ContinuedProcessingTaskRunner.identifier(projectID: projectID.uuidString.lowercased(), submission: submissionCount)
        log.record(.submitAttempt, detail: "bundle=\(Bundle.main.bundleIdentifier ?? "nil") identifier=\(id)")
        let result = await ContinuedProcessingTaskRunner.submit(
            identifier: id, title: "Background spike", subtitle: subtitle,
            recordExpiry: { log.record(.expired, detail: id) },
            onLaunch: { log.record(.launchHandler, detail: id) },
            onExpire: {})
        switch result {
        case .success(let handle):
            log.record(.submitted, detail: id)
            return handle
        case .failure(let refusal):
            log.record(refusal.stage == .register ? .registerFailed : .submitRefused, detail: refusal.description)
            return nil
        }
    }

    /// Sends one request and mirrors the runner into the task's progress and the activity until it ends.
    @available(iOS 26.0, *)
    private func drive(_ session: AgentChatSession, prompt: String, cap: Int, options: Options,
                       task: ContinuedProcessingHandle?, activity: LiveActivityController, log: BackgroundSpikeLog) async throws {
        session.send(prompt)
        var lastPhase = "", ticks: Int64 = 0, lastTurns = 0
        while session.isRunning {
            if Task.isCancelled { throw CancellationError() }
            if let runner = session.chat.currentRunner {
                let phase = Self.describe(runner.phase)
                if runner.turns != lastTurns { lastTurns = runner.turns; ticks = 0 }
                if phase != lastPhase { lastPhase = phase; log.record(.phase, detail: phase) }
                let isBuilding = phase == "building"
                if options.tickMode { ticks = min(ticks + 1, Self.unitsPerTurn - 1) }
                let completed = Int64(runner.turns) * Self.unitsPerTurn + (options.tickMode ? ticks / 2 : 0)
                let total = (!options.tickMode && isBuilding) ? -1 : Int64(cap) * Self.unitsPerTurn
                task?.setProgress(completed: completed, total: total)
                task?.update(title: "Background spike", subtitle: phase)
                log.record(.progress, value: Double(completed) / Double(Int64(cap) * Self.unitsPerTurn), detail: phase)
                activity.update(AgentActivityState(phase: isBuilding ? .building : .thinking, turnsUsed: runner.turns, turnCap: cap, line: phase))
            }
            try? await Task.sleep(for: Self.pollInterval)
        }
    }

    private func waitForForeground(_ log: BackgroundSpikeLog) async {
        while log.appState == .background { try? await Task.sleep(for: Self.pollInterval) }
    }

    // MARK: Notifications

    private func requestNotifications(_ log: BackgroundSpikeLog) {
        Task {
            let center = UNUserNotificationCenter.current()
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            let settings = await center.notificationSettings()
            log.record(.notification, detail: "authorization granted=\(granted) status=\(settings.authorizationStatus.rawValue)")
        }
    }

    private func notifyReadyToTest(_ log: BackgroundSpikeLog) async {
        let content = UNMutableNotificationContent()
        content.title = "Ready to test"
        content.body = "Background spike paused. Tap to return."
        content.sound = .default
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
            log.record(.notification, detail: "ready-to-test posted")
        } catch { log.record(.notification, detail: "post failed \(error)") }
    }

    // MARK: Helpers

    private static func describe(_ phase: AgentRunner.Phase) -> String {
        switch phase {
        case .idle: "idle"
        case .thinking(let turn): "thinking \(turn)"
        case .tool(let name): "tool \(name)"
        case .building: "building"
        case .runningApp: "running app"
        case .paused: "paused"
        case .asking: "asking"
        case .finished: "finished"
        }
    }

    private static func stamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: Date())
    }
}
