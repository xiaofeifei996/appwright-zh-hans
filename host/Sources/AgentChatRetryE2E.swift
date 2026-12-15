#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-agent-chat-retry-e2e`): a request that fails on an API error is retried, driven through
/// `AgentChatSession` with a `ScriptedBackend`, the real tools and the real `BuildService`. No network and no key.
///
/// Phase 1: one request writes a counter and builds it, then its next model call fails (a scripted HTTP 500). The card
/// would show Retry (`session.retryableRequest`). The scenario saves the thread and writes `PARKED`; the shell script
/// kills the app and relaunches it with `-agent-chat-retry-e2e-resume`.
/// Phase 2: the relaunched app loads the chat, finds the failed request still retryable and calls `session.retry()`,
/// the action the Retry button runs. The retried call must carry the very messages the failed one sent, the build is
/// not redone, and the request finishes as the same request (index 0, one prompt, counters accumulated).
/// Results: `Documents/agent-chat-retry-e2e/agent-chat-retry-e2e.json`, then `DONE`.
@MainActor
final class AgentChatRetryE2EScenario: ScriptedScenario {
    static let flag = "-agent-chat-retry-e2e"
    static let resumeFlag = "-agent-chat-retry-e2e-resume"
    static let projectName = "Agent Chat Retry E2E"
    static let prompt = "A counter with a plus button"
    static let timeout: Duration = .seconds(600)
    static let poll: Duration = .milliseconds(250)

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let device: String
        let osVersion: String
        let outcomeAfterFailure: String
        let outcomeAfterRetry: String
        let backendRequests: Int
    }

    /// What phase 1 leaves for phase 2.
    struct Phase1: Codable {
        let projectID: UUID
        let outcome: String
        let isRetryable: Bool
        let usageInput: Int
        let fileHashes: [String: String]
    }

    let openProjectID: UUID? = nil
    let settings = AgentSettings.demo(key: "dummy")

    private let store: ProjectStore
    private let buildModel: ProjectBuildModel
    private let output: URL
    private let runsRoot: URL
    private let isResume: Bool
    private let backend: ScriptedBackend
    private var setupError: String?

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> AgentChatRetryE2EScenario? {
        guard args.contains(flag) else { return nil }
        return AgentChatRetryE2EScenario(store: store, documents: documents, model: model, isResume: args.contains(resumeFlag))
    }

    private init(store: ProjectStore, documents: URL, model: ProjectBuildModel, isResume: Bool) {
        self.isResume = isResume
        backend = ScriptedBackend(isResume ? Script.resumeSteps : Script.steps)
        self.store = store
        buildModel = model
        output = documents.appendingPathComponent("agent-chat-retry-e2e")
        runsRoot = documents.appendingPathComponent("runs")
        let fm = FileManager.default
        if !isResume {
            try? fm.removeItem(at: output)
            for stale in store.list().projects where stale.name == Self.projectName { try? store.delete(stale.id) }
        }
        do { try fm.createDirectory(at: output, withIntermediateDirectories: true) } catch { setupError = "\(error)" }
        Task { await self.run() }
    }

    /// The real build pipeline with no app launches: this scenario is about the request, not the guest.
    lazy var kit: AgentKit = AgentKit(
        makeBackend: { [unowned self] _, _ in backend },
        makeBuilder: { [unowned self] in BuildOnly(inner: AgentBuildAdapter(model: buildModel)) },
        launch: {},
        runsRoot: runsRoot)

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    // MARK: Flow

    private func run() async {
        if let setupError { return finish(nil, reasons: ["setup failed: \(setupError)"]) }
        do {
            if isResume { try await retryAndFinish() } else { try await failAndPark() }
        } catch {
            finish(nil, reasons: ["scenario failed: \(error)"])
        }
    }

    private func failAndPark() async throws {
        let project = try store.create(name: Self.projectName)
        let session = kit.makeChat(project: project, store: store, settings: settings)
        session.send(Self.prompt)
        try await wait("the request to fail") { !session.isRunning }
        let thread = try require(session.chat.thread, "the thread")
        let summary = try require(thread.requests.last, "the failed request's summary")
        let phase1 = Phase1(projectID: project.id, outcome: summary.outcome, isRetryable: session.retryableRequest != nil,
                            usageInput: summary.usage.input, fileHashes: try fileHashes(project))
        try JSONEncoder().encode(phase1).write(to: output.appendingPathComponent("phase1.json"))
        try AgentThreadCodec.encode(thread).write(to: output.appendingPathComponent("thread-after-failure.json"))
        FileManager.default.createFile(atPath: output.appendingPathComponent("PARKED").path, contents: Data())
        // Parked: the shell script terminates the app here and relaunches it with the resume flag.
        while true { try await Task.sleep(for: .seconds(3_600)) }
    }

    private func retryAndFinish() async throws {
        let phase1 = try JSONDecoder().decode(Phase1.self, from: Data(contentsOf: output.appendingPathComponent("phase1.json")))
        let failedThread = try AgentThreadCodec.decode(Data(contentsOf: output.appendingPathComponent("thread-after-failure.json")))
        let project = try require(try? store.load(phase1.projectID), "the project saved by phase 1")
        let session = kit.makeChat(project: project, store: store, settings: settings)
        session.load()
        let retryableAfterRelaunch = session.retryableRequest?.index
        session.retry()
        let isRunningRightAway = session.isRunning
        try await wait("the retried request to finish") { !session.isRunning }

        let thread = try require(session.chat.thread, "the thread after the retry")
        let summary = try require(thread.requests.last, "the retried request's summary")
        var reasons: [String] = []
        func check(_ ok: Bool, _ reason: String) { if !ok { reasons.append(reason) } }
        check(phase1.outcome == "api_error", "request 1 ended \(phase1.outcome) instead of api_error")
        check(phase1.isRetryable, "the failed request wasn't retryable before the relaunch")
        check(retryableAfterRelaunch == 0, "after the relaunch Retry wasn't offered for request 1")
        check(isRunningRightAway, "Retry didn't put the request back to running")
        check(backend.requests.count == 1, "the retry made \(backend.requests.count) calls instead of 1 (completed turns were redone)")
        check(backend.requests.first?.messages == failedThread.messages, "the retried call didn't carry the failed call's messages")
        check(thread.requests.count == 1 && summary.index == 0, "the retried request isn't the same single request 1")
        check(summary.prompt == Self.prompt, "the prompt changed")
        check(summary.outcome == "succeeded", "the retried request ended \(summary.outcome)")
        check(thread.messages.filter { $0.role == .user && $0.content.contains { if case .text(let t) = $0 { t.contains(Self.prompt) } else { false } } }.count == 1,
              "the prompt was sent more than once")
        check(summary.usage.input > phase1.usageInput, "the counters didn't keep accumulating")
        check(try fileHashes(project) == phase1.fileHashes, "the retry changed files the first attempt had already written")
        check(session.retryableRequest == nil, "Retry is still offered after the request succeeded")
        check(session.lastError == nil, "session error: \(session.lastError ?? "")")
        try? FileManager.default.copyItem(at: AgentChat.threadURL(store: store, projectID: project.id),
                                          to: output.appendingPathComponent("thread.json"))
        finish(summary.outcome, reasons: reasons, afterFailure: phase1.outcome)
    }

    // MARK: Helpers

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private func require<T>(_ value: T?, _ what: String) throws -> T {
        guard let value else { throw Failure("missing \(what)") }
        return value
    }

    private func wait(_ what: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + Self.timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure("timed out waiting for \(what)") }
            try? await Task.sleep(for: Self.poll)
        }
    }

    private func fileHashes(_ project: Project) throws -> [String: String] {
        var contents: [String: String] = [:]
        for name in try store.load(project.id).fileOrder { contents[name] = try store.read(file: name, in: project.id) }
        return FileHashes.compute(contents)
    }

    private func finish(_ outcome: String?, reasons: [String], afterFailure: String = "-") {
        let result = Result(pass: outcome != nil && reasons.isEmpty, reasons: reasons, device: UIDevice.current.model,
                            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                            outcomeAfterFailure: afterFailure, outcomeAfterRetry: outcome ?? "-",
                            backendRequests: backend.requests.count)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("agent-chat-retry-e2e.json")) }
        try? buildModel.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }
}

/// Builds through the real pipeline and nothing else: the chat launches no app after a request.
private struct BuildOnly: AgentBuilding {
    let inner: AgentBuildAdapter
    func build(projectID: UUID) async -> AgentBuildResult { await inner.build(projectID: projectID) }
}

/// The scripted agent: write and build, then the API fails once; the retry finishes the request.
private enum Script {
    static let appSwift = """
    import SwiftUI

    @main
    struct AgentChatRetryE2EApp: App {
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
        .turn(AgentTurn(content: [write("w1", "App.swift", appSwift), write("w2", "ContentView.swift", contentView), build("b1")],
                        stopReason: .toolUse, usage: TokenUsage(input: 1_000, output: 300, cacheRead: 2_000),
                        servedModel: DemoModelID.opus)),
        .failure(AgentError.http(status: 500, body: "Internal server error (scripted)")),
    ]

    static let resumeSteps: [ScriptedBackend.Step] = [
        .turn(AgentTurn(content: [.text("Done: the counter builds.")], stopReason: .endTurn,
                        usage: TokenUsage(input: 1_200, output: 24, cacheRead: 2_400), servedModel: DemoModelID.opus)),
    ]

    private static func write(_ id: String, _ name: String, _ contents: String) -> ContentBlock {
        let input = JSONValue.object(["name": .string(name), "contents": .string(contents)])
        return .toolUse(id: id, name: "write_file", input: input, rawInput: input.serialized())
    }

    private static func build(_ id: String) -> ContentBlock {
        .toolUse(id: id, name: "build", input: JSONValue.object([JSONValue.Member]()), rawInput: "{}")
    }
}
#endif
