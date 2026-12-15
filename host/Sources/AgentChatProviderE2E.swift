#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-agent-chat-e2e -provider openai`): one chat request on an OpenAI model, through
/// `AgentChatSession`, `AgentBackendFactory` and the real `OpenAIChatBackend`, over a `ScriptedTransport` that streams
/// recorded-shape Chat Completions SSE in small chunks. The real tools and `BuildService` compile what the agent writes;
/// the `run` tool's handler is a stub that stores a real JPEG, so the screenshot path is the app's own. No network.
///
/// The agent writes ContentView.swift (a tool call split across chunks) and builds in parallel, runs the app with a
/// screenshot, then answers. Checks: every request went to api.openai.com with only the OpenAI key, as a Bearer token;
/// the tool results came back as `role: tool` messages; the screenshot came back as an `image_url` data URI in a user
/// message after them (never inside a tool message); the thread is stored on openai/gpt-5.5; the request was priced.
/// Results: `Documents/agent-chat-provider-e2e/agent-chat-provider-e2e.json`, then `DONE`.
@MainActor
final class AgentChatProviderE2EScenario: ScriptedScenario {
    static let flag = "-agent-chat-e2e"
    static let providerFlag = "-provider"
    static let projectName = "Agent Chat OpenAI E2E"
    static let prompt = "A screen that says hello in big letters"
    static let key = "sk-proj-E2E-SENTINEL"
    static let model = ModelMetadataTable.resolve(provider: .openai, id: "gpt-5.5")
    static let timeout: Duration = .seconds(600)
    static let poll: Duration = .milliseconds(250)

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let device: String
        let osVersion: String
        let outcomes: [String]
        let requests: Int
        let urls: [String]
        let costUSD: Double?
    }

    let openProjectID: UUID? = nil
    let settings: AgentSettingsModel

    private let store: ProjectStore
    private let buildModel: ProjectBuildModel
    private let output: URL
    private let runsRoot: URL
    private let transport = ScriptedTransport(Script.responses)
    private var setupError: String?
    private var runs = 0

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> AgentChatProviderE2EScenario? {
        guard args.contains(flag), let index = args.firstIndex(of: providerFlag), index + 1 < args.count,
              args[index + 1] == ModelProvider.openai.rawValue else { return nil }
        return AgentChatProviderE2EScenario(store: store, documents: documents, model: model)
    }

    private init(store: ProjectStore, documents: URL, model: ProjectBuildModel) {
        self.store = store
        buildModel = model
        output = documents.appendingPathComponent("agent-chat-provider-e2e")
        runsRoot = documents.appendingPathComponent("runs")
        settings = AgentSettings.demo(key: nil, providerKeys: [.openai: Self.key], models: [.openai: [Self.model]])
        settings.select(Self.model)
        let fm = FileManager.default
        try? fm.removeItem(at: output)
        for stale in store.list().projects where stale.name == Self.projectName { try? store.delete(stale.id) }
        do { try fm.createDirectory(at: output, withIntermediateDirectories: true) } catch { setupError = "\(error)" }
        Task { await self.run() }
    }

    /// The live factory over the scripted transport; the real build pipeline; a run handler that stores a screenshot.
    lazy var kit: AgentKit = AgentKit(
        makeBackend: { [unowned self] key, model in
            (try? AgentBackendFactory.make(model: model, keys: { $0 == model.provider ? key : nil }, custom: nil,
                                           transport: transport)) ?? FailingBackend(error: .unauthorized)
        },
        makeBuilder: { [unowned self] in BuildOnly(inner: AgentBuildAdapter(model: buildModel)) },
        launch: {},
        runsRoot: runsRoot,
        makeAppRunner: { [unowned self] _, runFolder in { [unowned self] request in self.stubRun(request, folder: runFolder()) } })

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    // MARK: Flow

    private func run() async {
        if let setupError { return finish(reasons: ["setup failed: \(setupError)"], outcomes: [], cost: nil) }
        do { try await chat() } catch { finish(reasons: ["scenario failed: \(error)"], outcomes: [], cost: nil) }
    }

    private func chat() async throws {
        let project = try store.create(name: Self.projectName)
        let session = kit.makeChat(project: project, store: store, settings: settings)
        try await sendAndWait(session, Self.prompt)
        let thread = try require(session.chat.thread, "the thread")
        let outcomes = thread.requests.map(\.outcome)
        let sent = transport.requests

        var reasons: [String] = []
        func check(_ ok: Bool, _ reason: String) { if !ok { reasons.append(reason) } }
        check(outcomes == ["succeeded"], "outcomes were \(outcomes)")
        check(thread.provider == .openai && thread.model == "gpt-5.5", "the thread is on \(thread.provider)/\(thread.model)")
        check(sent.count == Script.responses.count, "\(sent.count) requests instead of \(Script.responses.count)")
        for (index, request) in sent.enumerated() {
            check(request.url == "https://api.openai.com/v1/chat/completions", "request \(index + 1) went to \(request.url)")
            check(request.headers["Authorization"] == "Bearer \(Self.key)", "request \(index + 1) didn't carry the OpenAI key")
            check(request.headers["x-api-key"] == nil && request.headers["anthropic-version"] == nil,
                  "request \(index + 1) carried Anthropic headers")
        }
        let written = try? store.read(file: "ContentView.swift", in: project.id)
        check(written?.contains(Script.marker) == true, "ContentView.swift wasn't written from the split tool call")
        check(session.chat.currentRunner?.builds ?? 0 >= 1, "the request never built")
        checkMessages(sent, check)
        let cost = thread.requests.last?.costUSD
        check((cost ?? 0) > 0, "the request wasn't priced")
        check(session.lastError == nil, "session error: \(session.lastError ?? "")")
        try? FileManager.default.copyItem(at: AgentChat.threadURL(store: store, projectID: project.id),
                                          to: output.appendingPathComponent("thread.json"))
        for (index, request) in sent.enumerated() {
            try? request.body.write(to: output.appendingPathComponent("request-\(index + 1).json"))
        }
        finish(reasons: reasons, outcomes: outcomes, cost: cost)
    }

    /// Request 2 answers write and build with tool messages; request 3 answers the run with a tool message and then a
    /// user message carrying the screenshot.
    private func checkMessages(_ sent: [ScriptedTransport.Recorded], _ check: (Bool, String) -> Void) {
        guard sent.count >= 3 else { return }
        let second = messages(sent[1]), third = messages(sent[2])
        let toolIDs = second.filter { $0["role"]?.stringValue == "tool" }.compactMap { $0["tool_call_id"]?.stringValue }
        check(toolIDs == ["call_w1", "call_b1"], "request 2's tool messages were \(toolIDs)")
        guard let runIndex = third.firstIndex(where: { $0["tool_call_id"]?.stringValue == "call_r1" }) else {
            return check(false, "request 3 has no tool message for the run")
        }
        check(!third[runIndex].serialized().contains("image_url"), "the run's tool message carries an image")
        let after = third[(runIndex + 1)...].first
        check(after?["role"]?.stringValue == "user", "no user message follows the run's tool message")
        let hasImage: Bool = {
            guard case .array(let parts)? = after?["content"] else { return false }
            return parts.contains { $0["image_url"]?["url"]?.stringValue?.hasPrefix("data:image/jpeg;base64,") == true }
        }()
        check(hasImage, "the screenshot didn't come back as an image_url data URI")
    }

    private func messages(_ request: ScriptedTransport.Recorded) -> [JSONValue] {
        guard let body = try? JSONValue.parse(request.body), case .array(let items)? = body["messages"] else { return [] }
        return items
    }

    /// The app "ran" healthy for the window; a requested screenshot is a real JPEG stored where the app keeps them.
    private func stubRun(_ request: AgentAppRunRequest, folder: URL?) -> AgentAppRunReport {
        runs += 1
        guard request.screenshot, let folder else {
            return AgentAppRunReport(outcome: .running, ranForMs: request.seconds * 1000, logTail: "ready",
                                     leftOpen: request.isFinal)
        }
        let run = "app-run-\(runs)"
        let file = folder.appendingPathComponent(run).appendingPathComponent(RunsScreenshotStore.fileName)
        let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 80)).jpegData(withCompressionQuality: 0.8) { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 40, width: 40, height: 40))
        }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? jpeg.write(to: file)
        let shot = CapturedShot(run: run, file: "\(folder.lastPathComponent)/\(run)/\(RunsScreenshotStore.fileName)",
                                bytes: jpeg.count, width: 40, height: 80, blank: false, tree: "screen 40x80\nText \"Hello\" 0,0,40,40")
        return AgentAppRunReport(outcome: .running, ranForMs: request.seconds * 1000, logTail: "ready", shot: shot)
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
        if let error = session.lastError { throw Failure("the request failed: \(error)") }
    }

    private func finish(reasons: [String], outcomes: [String], cost: Double?) {
        let sent = transport.requests
        // Never write the key out, even in a failure reason.
        let safeReasons = reasons.map { $0.replacingOccurrences(of: Self.key, with: "<redacted>") }
        let result = Result(pass: safeReasons.isEmpty && !outcomes.isEmpty, reasons: safeReasons, device: UIDevice.current.model,
                            osVersion: ProcessInfo.processInfo.operatingSystemVersionString, outcomes: outcomes,
                            requests: sent.count, urls: sent.map(\.url), costUSD: cost)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("agent-chat-provider-e2e.json")) }
        try? buildModel.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }
}

/// Builds through the real pipeline and nothing else.
private struct BuildOnly: AgentBuilding {
    let inner: AgentBuildAdapter
    func build(projectID: UUID) async -> AgentBuildResult { await inner.build(projectID: projectID) }
}

/// Chat Completions SSE in the shape of the recorded fixtures (`openai-tool-call-split.sse`): text, then tool calls
/// whose arguments arrive in fragments, a finish chunk, and a usage chunk with empty choices.
private enum Script {
    static let marker = "Hello, OpenAI"
    static let contentView = """
    import SwiftUI

    struct ContentView: View {
        var body: some View {
            Text("\(marker)").font(.largeTitle)
        }
    }

    """

    static let responses: [String] = [
        stream(text: "Writing the view.", calls: [
            ("call_w1", "write_file", JSONValue.object([.init(key: "name", value: .string("ContentView.swift")),
                                                        .init(key: "contents", value: .string(contentView))]).serialized()),
            ("call_b1", "build", "{}"),
        ], usage: (1_800, 600, 0)),
        stream(text: nil, calls: [("call_r1", "run", #"{"seconds":3,"screenshot":true}"#)], usage: (2_400, 40, 1_536)),
        stream(text: "Done. It shows \(marker) in a large title.", calls: [], usage: (2_900, 30, 2_048)),
    ]

    private static func chunk(_ delta: JSONValue, finish: String? = nil) -> String {
        let choice = JSONValue.object([.init(key: "index", value: .int(0)), .init(key: "delta", value: delta),
                                       .init(key: "finish_reason", value: finish.map(JSONValue.string) ?? .null)])
        let body = JSONValue.object([.init(key: "id", value: .string("chatcmpl-e2e")),
                                     .init(key: "object", value: .string("chat.completion.chunk")),
                                     .init(key: "model", value: .string("gpt-5.5-2026-04-23")),
                                     .init(key: "choices", value: .array([choice]))])
        return "data: \(body.serialized())\n\n"
    }

    /// Each call's arguments in three fragments; the first fragment carries its ID and name.
    private static func stream(text: String?, calls: [(String, String, String)], usage: (Int, Int, Int)) -> String {
        var out = chunk(.object([.init(key: "role", value: .string("assistant")), .init(key: "content", value: .string(""))]))
        if let text {
            let middle = text.index(text.startIndex, offsetBy: text.count / 2)
            out += chunk(.object(["content": .string(String(text[..<middle]))]))
            out += chunk(.object(["content": .string(String(text[middle...]))]))
        }
        for (index, call) in calls.enumerated() {
            let pieces = thirds(call.2)
            for (n, piece) in pieces.enumerated() {
                var fragment: [JSONValue.Member] = [.init(key: "index", value: .int(index))]
                var function: [JSONValue.Member] = []
                if n == 0 {
                    fragment += [.init(key: "id", value: .string(call.0)), .init(key: "type", value: .string("function"))]
                    function.append(.init(key: "name", value: .string(call.1)))
                }
                function.append(.init(key: "arguments", value: .string(piece)))
                fragment.append(.init(key: "function", value: .object(function)))
                out += chunk(.object(["tool_calls": .array([.object(fragment)])]))
            }
        }
        out += chunk(.object([:]), finish: calls.isEmpty ? "stop" : "tool_calls")
        let usageBody = JSONValue.object([
            .init(key: "id", value: .string("chatcmpl-e2e")), .init(key: "model", value: .string("gpt-5.5-2026-04-23")),
            .init(key: "choices", value: .array([])),
            .init(key: "usage", value: .object([
                .init(key: "prompt_tokens", value: .int(usage.0)), .init(key: "completion_tokens", value: .int(usage.1)),
                .init(key: "prompt_tokens_details", value: .object(["cached_tokens": .int(usage.2)])),
            ])),
        ])
        return out + "data: \(usageBody.serialized())\n\n" + "data: [DONE]\n\n"
    }

    private static func thirds(_ text: String) -> [String] {
        let characters = Array(text)
        let size = max(1, (characters.count + 2) / 3)
        return stride(from: 0, to: characters.count, by: size).map { String(characters[$0..<min($0 + size, characters.count)]) }
    }
}
#endif
