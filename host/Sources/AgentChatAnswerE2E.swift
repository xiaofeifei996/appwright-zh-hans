#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-agent-chat-answer-e2e`): a question the agent answers in text, then a build, through
/// `AgentChatSession` with a `ScriptedBackend`, the real tools and the real `BuildService`. No network and no key.
///
/// Request 1 asks a question: the agent reads a file and ends its turn with a Markdown reply. It must finish as
/// "answered" with no build, no nudge call and the files untouched. Request 2 asks for a change: the agent writes,
/// builds and summarises, so it finishes "succeeded". Both replies must be read back from the thread per request.
/// Results: `Documents/agent-chat-answer-e2e/agent-chat-answer-e2e.json`, then `DONE`.
@MainActor
final class AgentChatAnswerE2EScenario: ScriptedScenario {
    static let flag = "-agent-chat-answer-e2e"
    static let projectName = "Agent Chat Answer E2E"
    static let question = "What does this app show right now?"
    static let reply = "## What it shows\n\nA **single screen** with a greeting.\n\n- No settings\n- No dark-mode tweaks\n\nWant me to change anything?"
    static let change = "Make the greeting bigger"
    static let summary = "The greeting is now a large title."
    static let timeout: Duration = .seconds(600)
    static let poll: Duration = .milliseconds(250)

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let device: String
        let osVersion: String
        let outcomes: [String]
        let backendRequests: Int
    }

    let openProjectID: UUID? = nil
    let settings = AgentSettings.demo(key: "dummy")

    private let store: ProjectStore
    private let buildModel: ProjectBuildModel
    private let output: URL
    private let runsRoot: URL
    private let backend = ScriptedBackend(Script.steps)
    private var setupError: String?

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> AgentChatAnswerE2EScenario? {
        guard args.contains(flag) else { return nil }
        return AgentChatAnswerE2EScenario(store: store, documents: documents, model: model)
    }

    private init(store: ProjectStore, documents: URL, model: ProjectBuildModel) {
        self.store = store
        buildModel = model
        output = documents.appendingPathComponent("agent-chat-answer-e2e")
        runsRoot = documents.appendingPathComponent("runs")
        let fm = FileManager.default
        try? fm.removeItem(at: output)
        for stale in store.list().projects where stale.name == Self.projectName { try? store.delete(stale.id) }
        do { try fm.createDirectory(at: output, withIntermediateDirectories: true) } catch { setupError = "\(error)" }
        Task { await self.run() }
    }

    /// The real build pipeline with no app launches: this scenario is about replies, not the guest.
    lazy var kit: AgentKit = AgentKit(
        makeBackend: { [unowned self] _, _ in backend },
        makeBuilder: { [unowned self] in BuildOnly(inner: AgentBuildAdapter(model: buildModel)) },
        launch: {},
        runsRoot: runsRoot)

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    // MARK: Flow

    private func run() async {
        if let setupError { return finish(reasons: ["setup failed: \(setupError)"], outcomes: []) }
        do { try await askThenBuild() } catch { finish(reasons: ["scenario failed: \(error)"], outcomes: []) }
    }

    private func askThenBuild() async throws {
        let project = try store.create(name: Self.projectName)
        let session = kit.makeChat(project: project, store: store, settings: settings)
        let before = try fileHashes(project)

        try await sendAndWait(session, Self.question)
        let afterQuestion = try fileHashes(project)
        let questionRunner = try require(session.chat.currentRunner, "the question's runner")
        let callsAfterQuestion = backend.requests.count
        let buildsDuringQuestion = questionRunner.builds
        let outcomeOne = try require(session.chat.thread?.requests.last?.outcome, "request 1's outcome")

        try await sendAndWait(session, Self.change)
        let thread = try require(session.chat.thread, "the thread")
        let outcomes = thread.requests.map(\.outcome)

        var reasons: [String] = []
        func check(_ ok: Bool, _ reason: String) { if !ok { reasons.append(reason) } }
        check(outcomeOne == "answered", "the question ended \(outcomeOne) instead of answered")
        check(buildsDuringQuestion == 0, "the question ran \(buildsDuringQuestion) builds")
        check(callsAfterQuestion == 2, "the question made \(callsAfterQuestion) model calls instead of 2 (a nudge was sent)")
        check(afterQuestion == before, "the question changed project files")
        let nudged = thread.messages.contains { message in
            message.content.contains { if case .text(let t) = $0 { t.contains("haven't built the current files") } else { false } }
        }
        check(!nudged, "the thread holds a build nudge")
        check(outcomes == ["answered", "succeeded"], "outcomes were \(outcomes)")
        check(session.chat.currentRunner?.builds ?? 0 >= 1, "the change request never built")
        let replies = thread.requests.map { thread.reply(for: $0) }
        check(replies.first == Self.reply, "request 1's reply wasn't the agent's final message")
        check(replies.last == Self.summary, "request 2's reply wasn't the agent's summary")
        check(session.lastError == nil, "session error: \(session.lastError ?? "")")
        try? FileManager.default.copyItem(at: AgentChat.threadURL(store: store, projectID: project.id),
                                          to: output.appendingPathComponent("thread.json"))
        finish(reasons: reasons, outcomes: outcomes)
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

    private func sendAndWait(_ session: AgentChatSession, _ prompt: String) async throws {
        session.send(prompt)
        let deadline = ContinuousClock.now + Self.timeout
        while session.isRunning {
            guard ContinuousClock.now < deadline else { throw Failure("timed out waiting for \"\(prompt)\"") }
            try? await Task.sleep(for: Self.poll)
        }
        if let error = session.lastError { throw Failure("the request \"\(prompt)\" failed: \(error)") }
    }

    private func fileHashes(_ project: Project) throws -> [String: String] {
        var contents: [String: String] = [:]
        for name in try store.load(project.id).fileOrder { contents[name] = try store.read(file: name, in: project.id) }
        return FileHashes.compute(contents)
    }

    private func finish(reasons: [String], outcomes: [String]) {
        let result = Result(pass: reasons.isEmpty && !outcomes.isEmpty, reasons: reasons, device: UIDevice.current.model,
                            osVersion: ProcessInfo.processInfo.operatingSystemVersionString, outcomes: outcomes,
                            backendRequests: backend.requests.count)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("agent-chat-answer-e2e.json")) }
        try? buildModel.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }
}

/// Builds through the real pipeline and nothing else: the chat launches no app after a request.
private struct BuildOnly: AgentBuilding {
    let inner: AgentBuildAdapter
    func build(projectID: UUID) async -> AgentBuildResult { await inner.build(projectID: projectID) }
}

/// The scripted agent: read and answer; then write, build and summarise.
private enum Script {
    static let contentView = """
    import SwiftUI

    struct ContentView: View {
        var body: some View {
            Text("Hello").font(.largeTitle)
        }
    }

    """

    static let steps: [ScriptedBackend.Step] = [
        .turn(AgentTurn(content: [call("r1", "read_file", ["name": .string("ContentView.swift")])], stopReason: .toolUse,
                        usage: TokenUsage(input: 1_000, output: 40), servedModel: DemoModelID.opus)),
        .turn(AgentTurn(content: [.text(AgentChatAnswerE2EScenario.reply)], stopReason: .endTurn,
                        usage: TokenUsage(input: 1_200, output: 90), servedModel: DemoModelID.opus)),
        .turn(AgentTurn(content: [call("w1", "write_file", ["name": .string("ContentView.swift"), "contents": .string(contentView)]),
                                  call("b1", "build", [:])], stopReason: .toolUse,
                        usage: TokenUsage(input: 1_400, output: 300), servedModel: DemoModelID.opus)),
        .turn(AgentTurn(content: [.text(AgentChatAnswerE2EScenario.summary)], stopReason: .endTurn,
                        usage: TokenUsage(input: 1_600, output: 20), servedModel: DemoModelID.opus)),
    ]

    private static func call(_ id: String, _ name: String, _ fields: [String: JSONValue]) -> ContentBlock {
        let input = JSONValue.object(fields.sorted { $0.key < $1.key }.map { JSONValue.Member(key: $0.key, value: $0.value) })
        return .toolUse(id: id, name: name, input: input, rawInput: input.serialized())
    }
}
#endif
