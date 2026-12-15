#if DEBUG
import AgentActivityModel
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-agent-chat-e2e-background`): one request that crosses the app leaving and coming back, with
/// the system's side recorded instead of real (a continued-processing task, the Live Activity, notifications, and a
/// scripted lifecycle). The scripted backend only answers a turn when the scenario allows it, so each step happens
/// at a known moment. Real: the chat session, coordinator, tools and `BuildService`.
///
/// 1. Foreground, sheet open: the request starts (task 1) and waits for its first turn.
/// 2. The app leaves; the turn asks a question. Task 1 completes and the question notification is recorded.
/// 3. The app returns and answers (task 2). The next turn is held.
/// 4. The app leaves again with the sheet closed; the turn writes, builds and runs the app. The run waits (ready to
///    test): task 2 completes and the ready notification is recorded.
/// 5. The app returns without the sheet: the run asks for it and must still wait. Then the sheet shows, the run happens (task 3).
/// 6. The app leaves a third time while the last turn is held, then the turn ends the request: the done notification.
///
/// `AgentChatE2EVerdict.evaluate(background:)` judges the recording. Writes
/// `Documents/agent-chat-e2e-background/agent-chat-e2e-background.json` and finally `DONE`.
@MainActor
final class AgentChatBackgroundE2EScenario: ScriptedScenario {
    static let flag = "-agent-chat-e2e-background"
    static let projectName = "Agent Background E2E"
    static let prompt = "Background e2e counter with a plus button"
    static let doneSummary = "Done: the counter builds and runs."
    static let answers = [AgentAnswer(questionID: "q1", choice: "Dark")]
    static let timeout: Duration = .seconds(300)
    static let poll: Duration = .milliseconds(100)

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let device: String
        let osVersion: String
        let requestOutcomes: [String]
        let activityPhases: [String]
        let activityEndedWith: String?
        let notifications: [String]
        let submissions: [String]
        let completions: [String]
        let turnNumbers: [Int]
        let sheetRequests: Int
    }

    let openProjectID: UUID? = nil
    let settings = AgentSettings.demo(key: "dummy")

    private let store: ProjectStore
    private let buildModel: ProjectBuildModel
    private let output: URL
    private let runsRoot: URL
    private let record = BackgroundRecord()
    private let lifecycle = ScriptedLifecycle()
    private let backend = GatedBackend(ScriptedBackend(Script.steps))
    private var setupError: String?

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> AgentChatBackgroundE2EScenario? {
        guard args.contains(flag) else { return nil }
        return AgentChatBackgroundE2EScenario(store: store, documents: documents, model: model)
    }

    private init(store: ProjectStore, documents: URL, model: ProjectBuildModel) {
        self.store = store
        buildModel = model
        output = documents.appendingPathComponent("agent-chat-e2e-background")
        runsRoot = documents.appendingPathComponent("runs")
        let fm = FileManager.default
        try? fm.removeItem(at: output)
        for stale in store.list().projects where stale.name == Self.projectName { try? store.delete(stale.id) }
        do { try fm.createDirectory(at: output, withIntermediateDirectories: true) } catch { setupError = "\(error)" }
        Task { await self.run() }
    }

    lazy var kit: AgentKit = AgentKit(
        makeBackend: { [unowned self] _, _ in backend },
        makeBuilder: { [unowned self] in SlowBuilder(inner: AgentBuildAdapter(model: buildModel)) },
        launch: {},
        runsRoot: runsRoot,
        makeAppRunner: AgentKit.appRunner(model: buildModel),
        background: services)

    private lazy var services = BackgroundServices(
        scheduler: RecordingScheduler(record: record), makePresenter: { [record] in RecordingPresenter(record: record) },
        notifier: RecordingNotifier(record: record), lifecycle: lifecycle, work: RecordingWork(record: record),
        observeLifecycle: { [lifecycle] in lifecycle.observe($0) },
        defaults: Self.freshDefaults(), counter: AgentSubmissionCounter(), now: Date.init,
        schedule: BackgroundServices.sleepingScheduler, requestAgentSheet: { [record] _ in record.sheetRequests += 1 },
        withdrawAgentSheet: { _ in })

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    private static func freshDefaults() -> UserDefaults {
        let name = "agent-chat-e2e-background"
        UserDefaults().removePersistentDomain(forName: name)
        return UserDefaults(suiteName: name) ?? .standard
    }

    // MARK: Flow

    private func run() async {
        if let setupError { return finish(nil, extra: ["setup failed: \(setupError)"]) }
        do { try await drive() } catch { finish(nil, extra: ["scenario failed: \(error)"]) }
    }

    private func drive() async throws {
        let project = try store.create(name: Self.projectName)
        let session = kit.makeChat(project: project, store: store, settings: settings)
        var extra: [String] = []

        // 1. Foreground with the sheet open.
        session.sheetVisibilityChanged(true)
        session.send(Self.prompt)
        try await wait("the first turn") { self.backend.turnsRequested == 1 && self.record.submissions.count == 1 }

        // 2. Leave: the turn asks a question.
        lifecycle.setForeground(false)
        backend.allow()
        try await wait("the question") {
            session.pendingAsk != nil && self.record.notifications.count == 1 && self.record.hasPhase(.asking)
        }

        // 3. Return and answer: a new task.
        lifecycle.setForeground(true)
        session.answer(Self.answers)
        try await wait("task 2 and the next turn") {
            self.record.submissions.count == 2 && self.backend.turnsRequested == 2 && self.record.hasPhase(.thinking, after: .asking)
        }

        // 4. Leave with the sheet closed: the turn builds and runs the app, which has to wait.
        session.sheetVisibilityChanged(false)
        lifecycle.setForeground(false)
        backend.allow()
        try await wait("the run to wait") {
            session.chat.pausedFor == .run && self.record.notifications.count == 2 && self.record.hasPhase(.readyToTest)
        }

        // 5. Return without the sheet: the run asked for it and is still waiting. Then the sheet shows and it runs.
        lifecycle.setForeground(true)
        try await wait("the waiting run to ask for the sheet") { self.record.sheetRequests > 0 }
        if session.chat.pausedFor != .run { extra.append("the run went ahead with the sheet closed") }
        session.sheetVisibilityChanged(true)
        try await wait("the run and the last turn") {
            self.backend.turnsRequested == 3 && self.record.submissions.count == 3
                && self.record.hasPhase(.thinking, after: .readyToTest)
        }

        // 6. Leave a third time; the last turn ends the request.
        lifecycle.setForeground(false)
        backend.allow()
        try await wait("the request to finish") { !session.isRunning && self.record.endedWith != nil }

        try await wait("the background time to be released") { self.record.assertionsOpen == 0 }
        if record.assertionsBegun < 3 { extra.append("background time was held \(record.assertionsBegun) times, expected at least 3 (question, ready, done)") }
        let requests = session.chat.thread?.requests ?? []
        let observation = AgentChatE2EVerdict.BackgroundObservation(
            activityPhases: record.phases, activityEndedWith: record.endedWith,
            notificationBodies: record.notifications.map(\.body), submissions: record.submissions,
            completions: record.completions, requestOutcomes: requests.map(\.outcome),
            turnNumbersInSummary: (requests.first?.log ?? []).compactMap {
                if case .turnUsage(let turn, _, _) = $0.kind { turn } else { nil }
            },
            expectedDoneSummary: Self.doneSummary)
        finish(observation, extra: extra + (session.lastError.map { ["the chat session reported: \($0)"] } ?? []))
    }

    private struct Timeout: Error, CustomStringConvertible {
        let what: String
        var description: String { "timed out waiting for \(what)" }
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + Self.timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Timeout(what: what) }
            try? await Task.sleep(for: Self.poll)
        }
    }

    // MARK: Output

    private func finish(_ observation: AgentChatE2EVerdict.BackgroundObservation?, extra: [String]) {
        let verdict = observation.map(AgentChatE2EVerdict.evaluate(background:)) ?? (pass: false, reasons: [])
        let reasons = extra + verdict.reasons
        let result = Result(
            pass: observation != nil && reasons.isEmpty, reasons: reasons, device: UIDevice.current.model,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            requestOutcomes: observation?.requestOutcomes ?? [], activityPhases: record.phases.map(\.rawValue),
            activityEndedWith: record.endedWith?.rawValue, notifications: record.notifications.map(\.body),
            submissions: record.submissions, completions: record.completions.map { "\($0.id):\($0.success)" },
            turnNumbers: observation?.turnNumbersInSummary ?? [], sheetRequests: record.sheetRequests)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) {
            try? data.write(to: output.appendingPathComponent("agent-chat-e2e-background.json"))
        }
        try? buildModel.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }
}

// MARK: Builder

/// The real build, held for a while after it returns so the Live Activity (which sends at most once a second) has a
/// `.building` state to show, as it would for a real, slower build. The runner stays in its building phase until the
/// build call returns.
@MainActor
private final class SlowBuilder: AgentLaunchBuilding, AgentAppLaunching {
    static let hold: Duration = .seconds(2.5)
    private let inner: AgentBuildAdapter
    init(inner: AgentBuildAdapter) { self.inner = inner }

    func build(projectID: UUID) async -> AgentBuildResult {
        let result = await inner.build(projectID: projectID)
        try? await Task.sleep(for: Self.hold)
        return result
    }

    func beginRequest() { inner.beginRequest() }
    func launchRequestBuild() async -> Bool { await inner.launchRequestBuild() }
    func peekRequestBuild() -> BuildOutcome? { inner.peekRequestBuild() }
    func launchForCheck(_ build: BuildOutcome, runDirectory: URL, shotAtMs: Int?, agentCheck: GuestAgentCheck) async -> GuestLaunchRecord? {
        await inner.launchForCheck(build, runDirectory: runDirectory, shotAtMs: shotAtMs, agentCheck: agentCheck)
    }
    func markLaunched(_ build: BuildOutcome) { inner.markLaunched(build) }
}

// MARK: Recorders

/// Everything the system side was asked to do, in order.
@MainActor
private final class BackgroundRecord {
    var submissions: [String] = []
    var completions: [AgentChatE2EVerdict.TaskCompletion] = []
    var phases: [AgentActivityState.Phase] = []
    var endedWith: AgentActivityState.Phase?
    var notifications: [AgentNotification] = []
    var sheetRequests = 0
    var assertionsBegun = 0
    var assertionsOpen = 0

    func hasPhase(_ phase: AgentActivityState.Phase) -> Bool { phases.contains(phase) }

    /// `phase` was shown after `earlier` was.
    func hasPhase(_ phase: AgentActivityState.Phase, after earlier: AgentActivityState.Phase) -> Bool {
        phases.drop(while: { $0 != earlier }).dropFirst().contains(phase)
    }
}

@MainActor
private final class RecordingHandle: ContinuedTaskHandle {
    private let id: String
    private let record: BackgroundRecord
    init(id: String, record: BackgroundRecord) { self.id = id; self.record = record }

    func setProgress(completed: Int, total: Int) {}
    func update(title: String, subtitle: String) {}
    func complete(success: Bool) { record.completions.append(.init(id: id, success: success)) }
}

@MainActor
private struct RecordingScheduler: ContinuedProcessingScheduling {
    let record: BackgroundRecord

    func submit(id: String, title: String, subtitle: String,
                onExpire: @escaping @MainActor () -> Void) async throws -> any ContinuedTaskHandle {
        record.submissions.append(id)
        return RecordingHandle(id: id, record: record)
    }
}

@MainActor
private struct RecordingPresenter: AgentActivityPresenting {
    let record: BackgroundRecord

    func start(_ attributes: AgentActivityAttributes, state: AgentActivityState) -> Bool {
        record.phases.append(state.phase)
        return true
    }

    func update(_ state: AgentActivityState) { record.phases.append(state.phase) }

    func end(_ state: AgentActivityState) {
        record.phases.append(state.phase)
        record.endedWith = state.phase
    }
}

@MainActor
private struct RecordingWork: BackgroundWorkAsserting {
    let record: BackgroundRecord

    func begin(_ name: String) -> any BackgroundWorkAssertion {
        record.assertionsBegun += 1
        record.assertionsOpen += 1
        return RecordedAssertion(record: record)
    }
}

@MainActor
private final class RecordedAssertion: BackgroundWorkAssertion {
    private let record: BackgroundRecord
    private var isEnded = false
    init(record: BackgroundRecord) { self.record = record }

    func end() {
        guard !isEnded else { return }
        isEnded = true
        record.assertionsOpen -= 1
    }
}

@MainActor
private struct RecordingNotifier: AgentNotifying {
    let record: BackgroundRecord
    func requestAuthorization() {}
    func post(_ notification: AgentNotification) { record.notifications.append(notification) }
}

/// The app's foreground state, set by the scenario; each change reaches the sessions' coordinators as the real
/// notifications do.
@MainActor
private final class ScriptedLifecycle: AppLifecycleObserving {
    private(set) var isForeground = true
    private var handlers: [@MainActor () -> Void] = []

    func observe(_ handler: @escaping @MainActor () -> Void) -> AnyObject {
        handlers.append(handler)
        return NSObject()
    }

    func setForeground(_ value: Bool) {
        isForeground = value
        handlers.forEach { $0() }
    }
}

/// Answers a turn only when the scenario allows it, so each step happens at a known moment.
private final class GatedBackend: AgentBackend, @unchecked Sendable {
    private let inner: ScriptedBackend
    private let lock = NSLock()
    private var permits = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var requested = 0

    init(_ inner: ScriptedBackend) { self.inner = inner }

    /// Turns the chat has asked for, answered or not.
    var turnsRequested: Int { lock.withLock { requested } }

    func allow() {
        let waiter: CheckedContinuation<Void, Never>? = lock.withLock {
            if waiters.isEmpty { permits += 1; return nil }
            return waiters.removeFirst()
        }
        waiter?.resume()
    }

    func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
              onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        lock.withLock { requested += 1 }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock {
                if permits > 0 { permits -= 1; return true }
                waiters.append(continuation)
                return false
            }
            if ready { continuation.resume() }
        }
        return try await inner.turn(system: system, messages: messages, tools: tools, onDelta: onDelta)
    }
}

/// Turn 1 asks a question; turn 2 writes the app, builds and runs it; turn 3 ends the request.
private enum Script {
    static let appSwift = """
    import SwiftUI

    @main
    struct AgentBackgroundE2EApp: App {
        var body: some Scene {
            WindowGroup { ContentView() }
        }
    }

    """

    static let contentView = """
    import SwiftUI

    struct ContentView: View {
        @State private var count = 0

        var body: some View {
            Button("Plus \\(count)") { count += 1 }
        }
    }

    """

    static let steps: [ScriptedBackend.Step] = [
        turn([ask("a1")], usage: TokenUsage(input: 900, output: 200, cacheWrite: 1_200)),
        turn([write("w1", "App.swift", appSwift), write("w2", "ContentView.swift", contentView), build("b1"), run("r1")],
             usage: TokenUsage(input: 1_800, output: 900, cacheRead: 1_200)),
        .turn(AgentTurn(content: [.text(AgentChatBackgroundE2EScenario.doneSummary)], stopReason: .endTurn,
                        usage: TokenUsage(input: 2_600, output: 24, cacheRead: 2_800),
                        servedModel: DemoModelID.opus)),
    ]

    private static func turn(_ content: [ContentBlock], usage: TokenUsage) -> ScriptedBackend.Step {
        .turn(AgentTurn(content: content, stopReason: .toolUse, usage: usage, servedModel: DemoModelID.opus))
    }

    private static func ask(_ id: String) -> ContentBlock {
        let question = JSONValue.object(["id": .string("q1"), "question": .string("Which colour scheme?"),
                                         "options": .array([.string("Light"), .string("Dark")]), "allow_text": .bool(false)])
        let input = JSONValue.object(["questions": .array([question])])
        return .toolUse(id: id, name: "ask_user", input: input, rawInput: input.serialized())
    }

    private static func write(_ id: String, _ name: String, _ contents: String) -> ContentBlock {
        let input = JSONValue.object(["name": .string(name), "contents": .string(contents)])
        return .toolUse(id: id, name: "write_file", input: input, rawInput: input.serialized())
    }

    private static func run(_ id: String) -> ContentBlock {
        .toolUse(id: id, name: "run", input: JSONValue.object([JSONValue.Member]()), rawInput: "{}")
    }

    private static func build(_ id: String) -> ContentBlock {
        .toolUse(id: id, name: "build", input: JSONValue.object([JSONValue.Member]()), rawInput: "{}")
    }
}
#endif
