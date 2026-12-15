#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-agent-chat-e2e`): one agent chat on one project, driven through `AgentChatSession` with a
/// `ScriptedBackend`, the real tools and the real `BuildService`. No network, no key.
///
/// Script: request 1 asks two questions (after an opaque thinking block), is answered in process, then writes a
/// crashing app, builds and runs it (the stub guest dies with a SIGTRAP and a Fatal error line), fixes it and builds;
/// its final check then launches the healthy app and leaves it open. Request 2 asks again and the scenario parks,
/// writing `ASKING`. The shell script kills the app and relaunches it with `-agent-chat-e2e-resume`: phase 2 loads
/// the saved thread, finds the pending ask, answers it, and request 2 finishes (rewrites `ContentView.swift`,
/// builds); its final check launches again; then Undo. The final check is each request's only launch: the chat
/// launches nothing after a request ends.
/// Network access: after request 1's questions the agent asks to use `komga.local:25600` (alone in its turn); the
/// scripted user is shown the approval card and allows it, and the code written afterwards references the domain. After
/// the relaunch request 2 asks for the same domain and must be answered at once, with no card. The verdict also reads
/// the packaged guest's Info.plist for `NSAllowsLocalNetworking`.
/// The verdict (`AgentChatE2EVerdict`) checks that both requests succeeded, the run and capture checks, that Undo
/// restores exactly the files and `fileOrder` request 1 left, that the undo note reached `thread.json`, that the
/// backend's request log shows request 2 starting from request 1's messages, and the question checks: both asks got
/// tool_results with the encoded answers, one summary per request with unbroken turn counts across the kill, and the
/// resumed run started from the saved thread plus the answer.
///
/// Phase 1 writes `ASKING`, `phase1.json` and the thread files the verdict needs; phase 2 reads them. The final run
/// writes `Documents/agent-chat-e2e/agent-chat-e2e.json`, `thread.json`, `build-log.txt` and finally `DONE`.
@MainActor
final class AgentChatE2EScenario: ScriptedScenario {
    static let flag = "-agent-chat-e2e"
    /// Set on the relaunch after the kill: finish request 2 from the saved thread.
    static let resumeFlag = "-agent-chat-e2e-resume"
    static let projectName = "Agent Chat E2E"
    static let prompts = ["Agent chat e2e counter with a plus button", "Make the count text bigger"]
    static let timeout: Duration = .seconds(600)
    static let launchTimeout: Duration = .seconds(90)
    static let poll: Duration = .milliseconds(250)

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let device: String
        let osVersion: String
        let requestOutcomes: [String]
        let launchCount: Int
        let fileOrderAfterRequest1: [String]
        let fileOrderAfterUndo: [String]
        let backendRequests: Int
        let resumedFromPendingAsk: Bool
    }

    /// What phase 1 leaves for phase 2 (the thread files sit beside it).
    struct Phase1: Codable {
        let projectID: UUID
        let filesAfterRequest1: FileStateRecord
        /// The icon in the project's manifest after request 1 (the script calls `set_app_icon`).
        let iconAfterRequest1: AppIcon?
        /// The project's display name after request 1 (the script names the app).
        let nameAfterRequest1: String?
        let launchCount: Int
        let launchCountsAtLaunchRequest: [Int]
        let backendRequests: Int
        /// The guest was showing when request 1 ended.
        let appOpenAfterRequest1: Bool
        /// The approval card the scripted user saw, the project's approved list and the guest's plist after request 1.
        let shownCard: NetworkApproval?
        let allowedDomainsAfterRequest1: [String]
        let sourceAfterRequest1: String
        let guestAllowsLocalNetworking: Bool?
    }

    struct FileStateRecord: Codable {
        let order: [String]
        let hashes: [String: String]
        init(_ state: AgentChatE2EVerdict.FileState) { order = state.order; hashes = state.hashes }
        var state: AgentChatE2EVerdict.FileState { .init(order: order, hashes: hashes) }
    }

    static let firstAnswers = [AgentAnswer(questionID: "q1", choice: "Dark"), AgentAnswer(questionID: "q2", youDecide: true)]
    static let secondAnswers = [AgentAnswer(questionID: "q1", choice: "Large"), AgentAnswer(questionID: "q2", text: "Keep it centred")]

    let openProjectID: UUID? = nil
    let settings = AgentSettings.demo(key: "dummy")

    private let store: ProjectStore
    private let buildModel: ProjectBuildModel
    private let probe: LaunchProbe
    private let output: URL
    private let runsRoot: URL
    private let isResume: Bool
    private let backend: ScriptedBackend
    private var setupError: String?
    /// Launches recorded before the kill, so phase 2's counts continue them.
    private var launchOffset = 0
    /// `probe.launchCount` each time a request's closing launch was requested, before it ran.
    private var launchCountsAtLaunchRequest: [Int] = []

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> AgentChatE2EScenario? {
        guard args.contains(flag) else { return nil }
        return AgentChatE2EScenario(store: store, documents: documents, model: model, isResume: args.contains(resumeFlag))
    }

    private init(store: ProjectStore, documents: URL, model: ProjectBuildModel, isResume: Bool) {
        self.isResume = isResume
        backend = ScriptedBackend(isResume ? Script.resumeSteps : Script.steps)
        self.store = store
        buildModel = model
        probe = LaunchProbe(launcher: model.launcher, presents: false)
        output = documents.appendingPathComponent("agent-chat-e2e")
        runsRoot = documents.appendingPathComponent("runs")
        let fm = FileManager.default
        if !isResume {
            try? fm.removeItem(at: output)
            for stale in store.list().projects where stale.name == Self.projectName { try? store.delete(stale.id) }
        }
        do { try fm.createDirectory(at: output, withIntermediateDirectories: true) } catch { setupError = "\(error)" }
        // Phase 1's first launch (request 1's run) crashes; the relaunched process starts numbering again, healthy.
        if !isResume, let stub = model.launcher.runtime as? StubGuestRuntime { stub.script = [1: Script.crashLaunch] }
        Task { await self.run() }
    }

    /// The real builder: chats launch through it, one build per request.
    lazy var kit: AgentKit = AgentKit(
        makeBackend: { [unowned self] _, _ in backend },
        makeBuilder: { [unowned self] in
            LaunchSnapshotBuilder(inner: AgentBuildAdapter(model: buildModel)) {
                self.launchCountsAtLaunchRequest.append(self.launchOffset + self.probe.launchCount)
            }
        },
        launch: {},
        runsRoot: runsRoot,
        makeAppRunner: AgentKit.appRunner(model: buildModel))

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    // MARK: Flow

    private func run() async {
        if let setupError { return finishWithFailure("setup failed: \(setupError)") }
        do {
            if isResume { try await resumeAndFinish() } else { try await askAndPark() }
        } catch {
            finishWithFailure("scenario failed: \(error)")
        }
    }

    private func finishWithFailure(_ reason: String) {
        write(nil, extra: [reason], resumed: false)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }

    /// Phase 1: request 1 (asks, is answered, builds), then request 2 asks and the scenario parks until it is killed.
    private func askAndPark() async throws {
        let project = try store.create(name: Self.projectName, isAutomaticName: true)
        let session = kit.makeChat(project: project, store: store, settings: settings)

        session.send(Self.prompts[0])
        try await wait(Self.timeout, "request 1's questions") { session.pendingAsk != nil }
        session.answer(Self.firstAnswers)
        // The agent then asks for the domain, and the scripted user allows it.
        try await wait(Self.timeout, "request 1's network approval") { session.pendingAsk?.approval != nil }
        let shownCard = session.pendingAsk?.approval
        session.answer([AgentAnswer(questionID: RequestNetworkAccess.questionID, choice: RequestNetworkAccess.allow)])
        // The run, then the final check: two launches, the app left open.
        try await finishedRequest(session, expectedLaunches: 2)
        let appOpenAfterOne = isAppOpen(project)
        let afterOne = try fileState(project)
        let sourceAfterOne = try afterOne.order.map { try store.read(file: $0, in: project.id) }.joined(separator: "\n")
        let allowedAfterOne = try store.load(project.id).allowedDomains
        let localNetworking = guestAllowsLocalNetworking()
        let threadAfterOne = session.chat.thread?.messages ?? []
        let requestsAfterOne = backend.requests.count

        session.send(Self.prompts[1])
        try await wait(Self.timeout, "request 2's questions") { session.pendingAsk != nil }
        let firstSend = backend.requests.indices.contains(requestsAfterOne) ? backend.requests[requestsAfterOne].messages : []
        let model = session.chat.thread?.model ?? DemoModelID.opus
        try save(threadAfterOne, model: model, as: "thread-after-1.json")
        try save(firstSend, model: model, as: "second-first-send.json")
        try FileManager.default.copyItem(at: AgentChat.threadURL(store: store, projectID: project.id),
                                         to: output.appendingPathComponent("thread-at-kill.json"))
        let phase1 = Phase1(projectID: project.id, filesAfterRequest1: FileStateRecord(afterOne),
                            iconAfterRequest1: try store.load(project.id).icon,
                            nameAfterRequest1: try store.load(project.id).displayName, launchCount: probe.launchCount,
                            launchCountsAtLaunchRequest: launchCountsAtLaunchRequest, backendRequests: backend.requests.count,
                            appOpenAfterRequest1: appOpenAfterOne, shownCard: shownCard,
                            allowedDomainsAfterRequest1: allowedAfterOne, sourceAfterRequest1: sourceAfterOne,
                            guestAllowsLocalNetworking: localNetworking)
        try JSONEncoder().encode(phase1).write(to: output.appendingPathComponent("phase1.json"))
        FileManager.default.createFile(atPath: output.appendingPathComponent("ASKING").path, contents: Data())
        // Parked: the shell script terminates the app here, mid-ask, and relaunches it with the resume flag.
        while true { try await Task.sleep(for: .seconds(3_600)) }
    }

    /// Phase 2: the relaunched app loads the saved thread, answers the pending ask, finishes request 2, then Undo.
    private func resumeAndFinish() async throws {
        let phase1 = try JSONDecoder().decode(Phase1.self, from: Data(contentsOf: output.appendingPathComponent("phase1.json")))
        launchOffset = phase1.launchCount
        launchCountsAtLaunchRequest = phase1.launchCountsAtLaunchRequest
        guard let project = try? store.load(phase1.projectID) else { throw Timeout(what: "the project saved by phase 1") }
        let session = kit.makeChat(project: project, store: store, settings: settings)
        session.load()
        let resumed = session.pendingAsk?.toolUseID == "a2"

        session.answer(Self.secondAnswers)
        try await finishedRequest(session, expectedLaunches: 1)
        let appOpenAfterTwo = isAppOpen(project)
        let afterTwo = try fileState(project)

        session.undo()
        let afterUndo = try fileState(project)
        let url = AgentChat.threadURL(store: store, projectID: project.id)
        try? FileManager.default.copyItem(at: url, to: output.appendingPathComponent("thread.json"))
        let persisted = try? AgentThreadCodec.decode(AgentThreadCodec.read(from: url))
        let observation = AgentChatE2EVerdict.Observation(
            requestOutcomes: session.chat.thread?.requests.map(\.outcome) ?? [],
            filesAfterRequest1: phase1.filesAfterRequest1.state, filesAfterRequest2: afterTwo, filesAfterUndo: afterUndo,
            threadMessagesAfterRequest1: try load("thread-after-1.json")?.messages ?? [],
            secondRequestFirstSend: try load("second-first-send.json")?.messages, persistedThread: persisted,
            launchCount: launchOffset + probe.launchCount, launchCountsAtLaunchRequest: launchCountsAtLaunchRequest,
            sessionLastError: session.lastError, iconAfterRequest1: phase1.iconAfterRequest1, nameAfterRequest1: phase1.nameAfterRequest1,
            questions: .init(expectedAnswers: [Self.firstAnswers, Self.secondAnswers],
                             threadAtKill: try load("thread-at-kill.json"),
                             firstSendAfterResume: backend.requests.first?.messages, resumedFromPendingAsk: resumed),
            runs: crashRunObservation(appOpen: [phase1.appOpenAfterRequest1, appOpenAfterTwo]),
            network: .init(expectedCard: Script.networkCard, shownCard: phase1.shownCard,
                           allowedDomainsAfterRequest1: phase1.allowedDomainsAfterRequest1,
                           sourceAfterRequest1: phase1.sourceAfterRequest1,
                           guestAllowsLocalNetworking: phase1.guestAllowsLocalNetworking))
        write(observation, extra: [], resumed: resumed, backendRequests: phase1.backendRequests + backend.requests.count)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }

    /// The last build's packaged guest sets `NSAppTransportSecurity.NSAllowsLocalNetworking`; nil if its plist can't be read.
    private func guestAllowsLocalNetworking() -> Bool? {
        guard let app = buildModel.lastOutcome?.guest?.appPath,
              let data = try? Data(contentsOf: URL(fileURLWithPath: app).appendingPathComponent("Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return (plist["NSAppTransportSecurity"] as? [String: Any])?["NSAllowsLocalNetworking"] as? Bool
    }

    /// The guest of `project` is running and on screen.
    private func isAppOpen(_ project: Project) -> Bool {
        buildModel.launcher.runningProjectID == project.id && buildModel.launcher.isShowingGuest
    }

    /// The crashed run's capture files: the `app-run-<n>` folder whose `result.json` carries a `launch.crash`.
    private func crashRunObservation(appOpen: [Bool]) -> AgentChatE2EVerdict.RunObservation {
        struct Result: Decodable {
            struct Launch: Decodable { let crash: GuestCrashSummary? }
            let launch: Launch?
        }
        let fm = FileManager.default
        let folders = (fm.enumerator(at: runsRoot, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.lastPathComponent.hasPrefix("app-run-") }
            .sorted { $0.path < $1.path }
        for folder in folders {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("result.json")),
                  let crash = (try? JSONDecoder().decode(Result.self, from: data))?.launch?.crash else { continue }
            return .init(crashRunHasOutputFile: fm.fileExists(atPath: folder.appendingPathComponent("guest-output.txt").path),
                         crashRecordedInResult: crash.reasonLine, appOpenAfterRequest: appOpen)
        }
        return .init(crashRunHasOutputFile: false, crashRecordedInResult: nil, appOpenAfterRequest: appOpen)
    }

    private func save(_ messages: [AgentMessage], model: String, as name: String) throws {
        try AgentThreadCodec.encode(AgentThread(model: model, messages: messages)).write(to: output.appendingPathComponent(name))
    }

    private func load(_ name: String) throws -> AgentThread? {
        try? AgentThreadCodec.decode(Data(contentsOf: output.appendingPathComponent(name)))
    }

    /// Waits for the request in flight to finish and, if it succeeded, for its launch to be recorded.
    private func finishedRequest(_ session: AgentChatSession, expectedLaunches: Int) async throws {
        try await wait(Self.timeout, "the request to finish") { !session.isRunning }
        guard session.chat.thread?.requests.last?.outcome == "succeeded" else { return }
        try await wait(Self.launchTimeout, "the launch to be recorded") { self.probe.launchCount >= expectedLaunches }
    }

    private struct Timeout: Error, CustomStringConvertible {
        let what: String
        var description: String { "timed out waiting for \(what)" }
    }

    private func wait(_ limit: Duration, _ what: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Timeout(what: what) }
            try? await Task.sleep(for: Self.poll)
        }
    }

    private func fileState(_ project: Project) throws -> AgentChatE2EVerdict.FileState {
        let order = try store.load(project.id).fileOrder
        var contents: [String: String] = [:]
        for name in order { contents[name] = try store.read(file: name, in: project.id) }
        return AgentChatE2EVerdict.FileState(order: order, hashes: FileHashes.compute(contents))
    }

    // MARK: Output

    private func write(_ observation: AgentChatE2EVerdict.Observation?, extra: [String], resumed: Bool,
                       backendRequests: Int? = nil) {
        var verdict: (pass: Bool, reasons: [String]) = (false, [])
        if let observation { verdict = AgentChatE2EVerdict.evaluate(observation) }
        let reasons = extra + verdict.reasons
        let result = Result(
            pass: observation != nil && reasons.isEmpty, reasons: reasons, device: UIDevice.current.model,
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            requestOutcomes: observation?.requestOutcomes ?? [], launchCount: observation?.launchCount ?? probe.launchCount,
            fileOrderAfterRequest1: observation?.filesAfterRequest1.order ?? [],
            fileOrderAfterUndo: observation?.filesAfterUndo.order ?? [],
            backendRequests: backendRequests ?? backend.requests.count, resumedFromPendingAsk: resumed)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("agent-chat-e2e.json")) }
        try? buildModel.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
    }
}

/// The scripted agent for both requests: write and build, then end the turn.
private enum Script {
    static let appSwift = """
    import SwiftUI

    @main
    struct AgentChatE2EApp: App {
        var body: some Scene {
            WindowGroup { ContentView() }
        }
    }

    """

    /// The server the scripted app talks to: asked for with `request_network_access` before any file is written.
    static let server = "komga.local:25600"
    static let networkCard = NetworkApproval(domain: server, reason: "Sync the count with your comic server.", isLocal: true)

    static func contentView(font: String) -> String {
        """
        import SwiftUI

        struct ContentView: View {
            @State private var count = 0
            private let server = URL(string: "http://\(server)")

            var body: some View {
                Button("Plus \\(count)") { count += 1 }
                    .font(.\(font))
                    .accessibilityHint(server?.absoluteString ?? "")
            }
        }

        """
    }

    /// Request 1's first draft: it builds and then dies at launch on a force-unwrapped nil.
    static let crashingContentView = """
    import SwiftUI

    struct ContentView: View {
        @State private var count = 0
        private let title: String? = nil

        var body: some View {
            Button("\\(title!) \\(count)") { count += 1 }
        }
    }

    """

    /// What the stub guest does on request 1's run: print, then die with a SIGTRAP.
    static let crashLaunch = StubLaunchScript(
        output: ["booting", "Fatal error: Unexpectedly found nil while unwrapping an Optional value"],
        crash: .signal(5, name: "SIGTRAP", frames: ["0 AgentChatE2E 0x1 ContentView.body.getter + 80"]))

    static let thinking = JSONValue.object([
        "type": .string("thinking"), "thinking": .string("Plan: write the app, then build it."),
        "signature": .string("c2NyaXB0ZWQtc2lnbmF0dXJl"),
    ])

    /// Phase 1: request 1 asks, then writes and builds; request 2 asks and the process is killed.
    static let steps: [ScriptedBackend.Step] = [
        turn([.opaque(thinking), ask("a1", [
            ("q1", "Which colour scheme?", ["Light", "Dark"], false), ("q2", "Anything else it should show?", [], true)])],
             usage: TokenUsage(input: 900, output: 400, cacheWrite: 1_200)),
        turn([networkRequest("n1")], usage: TokenUsage(input: 1_300, output: 60, cacheRead: 1_200)),
        turn([setAppIcon("i1", AgentChatE2EVerdict.expectedIcon), write("w1", "App.swift", appSwift),
              write("w2", "ContentView.swift", crashingContentView), build("b1")],
             usage: TokenUsage(input: 1_800, output: 900, cacheWrite: 2_400)),
        turn([run("r1")], usage: TokenUsage(input: 2_600, output: 40, cacheRead: 2_400)),
        turn([write("w4", "ContentView.swift", contentView(font: "body")), build("b3")],
             usage: TokenUsage(input: 3_000, output: 300, cacheRead: 2_400)),
        done("Done: the counter builds and runs.", usage: TokenUsage(input: 3_400, output: 24, cacheRead: 2_800)),
        turn([ask("a2", [("q1", "How large should the text be?", ["Large", "Larger"], false),
                         ("q2", "Any other change to the button?", [], true)])],
             usage: TokenUsage(input: 700, output: 300, cacheRead: 5_500)),
    ]

    /// Phase 2, after the relaunch: the rest of request 2.
    static let resumeSteps: [ScriptedBackend.Step] = [
        // Already approved in request 1: answered at once, no card.
        turn([networkRequest("n2")], usage: TokenUsage(input: 800, output: 60, cacheRead: 5_800)),
        turn([write("w3", "ContentView.swift", contentView(font: "largeTitle")), build("b2")],
             usage: TokenUsage(input: 900, output: 300, cacheRead: 5_800)),
        done("Done: the text is bigger.", usage: TokenUsage(input: 1_100, output: 24, cacheRead: 6_100)),
    ]

    private static func ask(_ id: String, _ questions: [(id: String, text: String, options: [String], allowText: Bool)]) -> ContentBlock {
        let items = questions.map { q in
            JSONValue.object(["id": .string(q.id), "question": .string(q.text), "options": .array(q.options.map { .string($0) }),
                              "allow_text": .bool(q.allowText)])
        }
        let input = JSONValue.object(["questions": .array(items)])
        return .toolUse(id: id, name: "ask_user", input: input, rawInput: input.serialized())
    }

    private static func networkRequest(_ id: String) -> ContentBlock {
        let input = JSONValue.object(["domain": .string(networkCard.domain), "reason": .string(networkCard.reason)])
        return .toolUse(id: id, name: RequestNetworkAccess.name, input: input, rawInput: input.serialized())
    }

    private static func turn(_ content: [ContentBlock], usage: TokenUsage) -> ScriptedBackend.Step {
        .turn(AgentTurn(content: content, stopReason: .toolUse, usage: usage, servedModel: DemoModelID.opus))
    }

    private static func done(_ text: String, usage: TokenUsage) -> ScriptedBackend.Step {
        .turn(AgentTurn(content: [.text(text)], stopReason: .endTurn, usage: usage, servedModel: DemoModelID.opus))
    }

    private static func write(_ id: String, _ name: String, _ contents: String) -> ContentBlock {
        let input = JSONValue.object(["name": .string(name), "contents": .string(contents)])
        return .toolUse(id: id, name: "write_file", input: input, rawInput: input.serialized())
    }

    private static func setAppIcon(_ id: String, _ icon: AppIcon) -> ContentBlock {
        let input = JSONValue.object(["symbol": .string(icon.symbol), "tint": .string(icon.tint.rawValue),
                                      "name": .string(AgentChatE2EVerdict.expectedName)])
        return .toolUse(id: id, name: "set_app_icon", input: input, rawInput: input.serialized())
    }

    private static func run(_ id: String) -> ContentBlock {
        .toolUse(id: id, name: "run", input: JSONValue.object([JSONValue.Member]()), rawInput: "{}")
    }

    private static func build(_ id: String) -> ContentBlock {
        .toolUse(id: id, name: "build", input: JSONValue.object([JSONValue.Member]()), rawInput: "{}")
    }
}

/// Wraps the real adapter and notes the launch count whenever the chat asks for a launch after a request ended. The
/// final check leaves the app open, so the chat must never ask: any entry is the old double launch.
@MainActor
private final class LaunchSnapshotBuilder: AgentLaunchBuilding, AgentAppLaunching {
    private let inner: AgentBuildAdapter
    private let willLaunch: @MainActor () -> Void

    init(inner: AgentBuildAdapter, willLaunch: @escaping @MainActor () -> Void) {
        self.inner = inner
        self.willLaunch = willLaunch
    }

    func build(projectID: UUID) async -> AgentBuildResult { await inner.build(projectID: projectID) }
    func beginRequest() { inner.beginRequest() }

    func launchRequestBuild() async -> Bool {
        willLaunch()
        return await inner.launchRequestBuild()
    }

    // The final check launches through the inner adapter.
    func peekRequestBuild() -> BuildOutcome? { inner.peekRequestBuild() }
    func launchForCheck(_ build: BuildOutcome, runDirectory: URL, shotAtMs: Int?, agentCheck: GuestAgentCheck) async -> GuestLaunchRecord? {
        await inner.launchForCheck(build, runDirectory: runDirectory, shotAtMs: shotAtMs, agentCheck: agentCheck)
    }
    func markLaunched(_ build: BuildOutcome) { inner.markLaunched(build) }
}
#endif
