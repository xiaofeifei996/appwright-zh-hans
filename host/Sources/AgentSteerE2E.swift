#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-agent-steer-e2e`): steering a running request through `AgentChatSession` with a
/// `ScriptedBackend`, the real tools and the real `BuildService`. No network and no key.
///
/// Request 1: the user adds three messages during the first turn and takes one back. The first tool round delivers
/// the other two in order, as one text block after its results, and the log gets a "You added" entry. During the
/// final turn a fourth message is added: it must not be lost, so it is sent as request 2 on its own. Request 3 is
/// cancelled with a message queued: the text comes back as the composer's draft and no request starts.
/// Results: `Documents/agent-steer-e2e/agent-steer-e2e.json`, then `DONE`.
@MainActor
final class AgentSteerE2EScenario: ScriptedScenario {
    static let flag = "-agent-steer-e2e"
    static let projectName = "Agent Steer E2E"
    static let prompt = "Make a greeting"
    static let first = "make it bigger"
    static let withdrawn = "ignore this one"
    static let second = "and blue"
    static let late = "one more thing"
    static let held = "held when cancelled"
    static let refused = "sent while another request ran"
    static let frame = "The user added this while you were working:"
    static let timeout: Duration = .seconds(600)
    static let poll: Duration = .milliseconds(250)

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let device: String
        let osVersion: String
        let outcomes: [String]
        let prompts: [String]
        let backendRequests: Int
    }

    let openProjectID: UUID? = nil
    let settings = AgentSettings.demo(key: "dummy")

    private let store: ProjectStore
    private let buildModel: ProjectBuildModel
    private let output: URL
    private let runsRoot: URL
    private let scripted = ScriptedBackend(Script.steps)
    private var session: AgentChatSession?
    private var observed = Observed()
    private var setupError: String?

    /// What the hook saw from inside the run, where the queue is still readable.
    private struct Observed {
        var queuedAfterThree: [String] = []
        var queuedAfterWithdraw: [String] = []
        var refusedBeforeRun: Bool?
        var queuedAtFinalTurn: [String] = []
    }

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> AgentSteerE2EScenario? {
        guard args.contains(flag) else { return nil }
        return AgentSteerE2EScenario(store: store, documents: documents, model: model)
    }

    private init(store: ProjectStore, documents: URL, model: ProjectBuildModel) {
        self.store = store
        buildModel = model
        output = documents.appendingPathComponent("agent-steer-e2e")
        runsRoot = documents.appendingPathComponent("runs")
        let fm = FileManager.default
        try? fm.removeItem(at: output)
        for stale in store.list().projects where stale.name == Self.projectName { try? store.delete(stale.id) }
        do { try fm.createDirectory(at: output, withIntermediateDirectories: true) } catch { setupError = "\(error)" }
        Task { await self.run() }
    }

    /// The real build pipeline with no app launches: this scenario is about steering, not the guest.
    lazy var kit: AgentKit = AgentKit(
        makeBackend: { [unowned self] _, _ in HookedBackend(inner: scripted) { [weak self] n in self?.onRequest(n) } },
        makeBuilder: { [unowned self] in BuildOnly(inner: AgentBuildAdapter(model: buildModel)) },
        launch: {},
        runsRoot: runsRoot)

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    // MARK: The user, as the backend's requests go by

    /// Called as the backend is asked for its n-th turn, on the main actor: the moments the user types.
    private func onRequest(_ n: Int) {
        guard let session else { return }
        switch n {
        case 1:
            [Self.first, Self.withdrawn, Self.second].forEach { session.steer($0) }
            observed.queuedAfterThree = session.queuedSteer.map(\.text)
            if let doomed = session.queuedSteer.first(where: { $0.text == Self.withdrawn }) { session.withdrawSteer(doomed.id) }
            observed.queuedAfterWithdraw = session.queuedSteer.map(\.text)
        case 3:
            session.steer(Self.late)
            observed.queuedAtFinalTurn = session.queuedSteer.map(\.text)
        case 5:
            // The follow-up that can't start (a request is running, as when the user sends during the app launch)
            // goes back to the composer instead of vanishing.
            session.apply(.send(Self.refused))
            session.steer(Self.held)
            session.cancel()
        default: break
        }
    }

    // MARK: Flow

    private func run() async {
        if let setupError { return finish(reasons: ["setup failed: \(setupError)"], outcomes: [], prompts: []) }
        do { try await steer() } catch { finish(reasons: ["scenario failed: \(error)"], outcomes: [], prompts: []) }
    }

    private func steer() async throws {
        let project = try store.create(name: Self.projectName)
        let session = kit.makeChat(project: project, store: store, settings: settings)
        self.session = session
        observed.refusedBeforeRun = !session.steer("nothing is running")

        session.send(Self.prompt)
        try await waitForIdle(session, requests: 2, "request 1 and the auto-sent request 2")
        let afterAuto = try require(session.chat.thread, "the thread after the auto-sent request")

        session.send("A third request")
        try await waitForIdle(session, requests: 3, "the cancelled request")
        let thread = try require(session.chat.thread, "the thread")
        let returned = session.returnedDraft

        var reasons: [String] = []
        func check(_ ok: Bool, _ reason: String) { if !ok { reasons.append(reason) } }
        check(observed.refusedBeforeRun == true, "a message was accepted with nothing running")
        check(observed.queuedAfterThree == [Self.first, Self.withdrawn, Self.second],
              "the pending bubbles were \(observed.queuedAfterThree) after three messages")
        check(observed.queuedAfterWithdraw == [Self.first, Self.second], "withdrawing left \(observed.queuedAfterWithdraw)")

        let sent = scripted.requests
        let delivery = sent.dropFirst().first?.messages.last
        let steerText = delivery?.content.compactMap { block -> String? in if case .text(let t) = block { t } else { nil } }.last
        check(delivery?.content.first.map { if case .toolResult = $0 { true } else { false } } == true,
              "the delivering message doesn't start with the tool result")
        check(steerText?.hasPrefix(Self.frame) == true, "the steer block isn't framed: \(steerText ?? "none")")
        check(steerText.map { $0.contains(Self.first) && $0.contains(Self.second) && !$0.contains(Self.withdrawn)
                && ($0.range(of: Self.first)!.lowerBound < $0.range(of: Self.second)!.lowerBound) } == true,
              "the steer block lacks the two messages in order, or holds the withdrawn one")
        let firstRequest = afterAuto.requests.first
        check(firstRequest?.log.contains { $0.kind == .userAdded(text: Self.first + "\n\n" + Self.second) } == true,
              "request 1's log has no You-added entry")
        check(observed.queuedAtFinalTurn == [Self.late], "the late message wasn't queued during the final turn")
        check(afterAuto.requests.map(\.prompt) == [Self.prompt, Self.late],
              "the late message wasn't sent as request 2: \(afterAuto.requests.map(\.prompt))")
        check(afterAuto.requests.map(\.outcome) == ["succeeded", "answered"],
              "outcomes after the auto-send were \(afterAuto.requests.map(\.outcome))")
        let lateInThread = afterAuto.messages.filter { message in
            message.content.contains { if case .text(let t) = $0 { t.contains(Self.late) } else { false } }
        }
        check(lateInThread.count == 1, "the late message is in the thread \(lateInThread.count) times")
        check(thread.requests.count == 3 && thread.requests.last?.outcome == "cancelled",
              "request 3 ended \(thread.requests.last?.outcome ?? "none") (\(thread.requests.count) requests)")
        check(returned == Self.refused + "\n\n" + Self.held,
              "the composer got \(returned ?? "nothing") instead of the refused follow-up and the held text")
        check(!thread.requests.contains { $0.prompt == Self.refused }, "the refused follow-up started a request")
        check(!thread.messages.contains { $0.content.contains { if case .text(let t) = $0 { t.contains(Self.held) } else { false } } },
              "the held text reached the thread")
        check(sent.count == 5, "the backend was asked \(sent.count) times instead of 5")
        check(session.lastError == nil, "session error: \(session.lastError ?? "")")
        try? FileManager.default.copyItem(at: AgentChat.threadURL(store: store, projectID: project.id),
                                          to: output.appendingPathComponent("thread.json"))
        finish(reasons: reasons, outcomes: thread.requests.map(\.outcome), prompts: thread.requests.map(\.prompt))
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

    /// Waits until the thread holds `requests` requests and the session has stopped running, which covers the request it
    /// starts by itself when the first finishes (it may idle for a moment while the build launches).
    private func waitForIdle(_ session: AgentChatSession, requests: Int, _ what: String) async throws {
        let deadline = ContinuousClock.now + Self.timeout
        try? await Task.sleep(for: Self.poll)
        while session.isRunning || (session.chat.thread?.requests.count ?? 0) < requests {
            guard ContinuousClock.now < deadline else { throw Failure("timed out waiting for \(what)") }
            try? await Task.sleep(for: Self.poll)
        }
    }

    private func finish(reasons: [String], outcomes: [String], prompts: [String]) {
        let result = Result(pass: reasons.isEmpty && !outcomes.isEmpty, reasons: reasons, device: UIDevice.current.model,
                            osVersion: ProcessInfo.processInfo.operatingSystemVersionString, outcomes: outcomes,
                            prompts: prompts, backendRequests: scripted.requests.count)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("agent-steer-e2e.json")) }
        try? buildModel.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }
}

/// Calls `onRequest(n)` on the main actor as the n-th turn is asked for, the way the user types while the model works.
private struct HookedBackend: AgentBackend {
    let inner: ScriptedBackend
    let onRequest: @MainActor @Sendable (Int) -> Void

    func turn(system: String, messages: [AgentMessage], tools: [ToolSpec],
              onDelta: @Sendable (AgentDelta) -> Void) async throws -> AgentTurn {
        let number = inner.requests.count + 1
        await onRequest(number)
        return try await inner.turn(system: system, messages: messages, tools: tools, onDelta: onDelta)
    }
}

/// Builds through the real pipeline and nothing else: the chat launches no app after a request.
private struct BuildOnly: AgentBuilding {
    let inner: AgentBuildAdapter
    func build(projectID: UUID) async -> AgentBuildResult { await inner.build(projectID: projectID) }
}

/// The scripted agent. Backend request 1 reads; 2 writes and builds (the round that delivers the steer); 3 closes
/// request 1 (the late message is queued during it); 4 answers the auto-sent request 2; 5 hangs in request 3 until
/// the scenario cancels it.
private enum Script {
    static let contentView = """
    import SwiftUI

    struct ContentView: View {
        var body: some View {
            Text("Hello").font(.largeTitle).foregroundStyle(.blue)
        }
    }

    """

    private static let model = DemoModelID.opus

    static let steps: [ScriptedBackend.Step] = [
        .turn(AgentTurn(content: [call("r1", "read_file", ["name": .string("ContentView.swift")])], stopReason: .toolUse,
                        usage: TokenUsage(input: 1_000, output: 40), servedModel: model)),
        .turn(AgentTurn(content: [call("w1", "write_file", ["name": .string("ContentView.swift"), "contents": .string(contentView)]),
                                  call("b1", "build", [:])], stopReason: .toolUse,
                        usage: TokenUsage(input: 1_400, output: 300), servedModel: model)),
        .turn(AgentTurn(content: [.text("The greeting is now big and blue.")], stopReason: .endTurn,
                        usage: TokenUsage(input: 1_600, output: 20), servedModel: model)),
        .turn(AgentTurn(content: [.text("Noted: nothing more to change.")], stopReason: .endTurn,
                        usage: TokenUsage(input: 1_700, output: 20), servedModel: model)),
        .hang,
    ]

    private static func call(_ id: String, _ name: String, _ fields: [String: JSONValue]) -> ContentBlock {
        let input = JSONValue.object(fields.sorted { $0.key < $1.key }.map { JSONValue.Member(key: $0.key, value: $0.value) })
        return .toolUse(id: id, name: name, input: input, rawInput: input.serialized())
    }
}
#endif
