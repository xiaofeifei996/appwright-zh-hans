#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-agent-chat-history-e2e`): chat history on one project, driven through `AgentChatSession` with
/// a `ScriptedBackend`, the real tools and the real `BuildService`. No network and no key. There is no Foundation
/// Models titler here, so titles are the prompt fallback.
///
/// Phase 1: chat A makes two requests (write the counter, then a bigger font), New Chat, chat B makes one request that
/// adds `Banner.swift`, then the scenario writes `PARKED`. The shell script kills the app and relaunches it with
/// `-agent-chat-history-e2e-resume`.
/// Phase 2: the relaunched app reopens A, A makes a third request (a bigger font again), then Undo. The verdict
/// (`AgentChatHistoryE2EVerdict`) checks the list, that request 3 continued A's conversation, that Undo restored A's
/// file, and that B's archived chat is whole. Results: `Documents/agent-chat-history-e2e/agent-chat-history-e2e.json`
/// and finally `DONE`.
@MainActor
final class AgentChatHistoryE2EScenario: ScriptedScenario {
    static let flag = "-agent-chat-history-e2e"
    static let resumeFlag = "-agent-chat-history-e2e-resume"
    static let projectName = "Agent Chat History E2E"
    static let promptsA = ["Chat A: a counter with a plus button", "Chat A: make the count text bigger"]
    static let promptB = "Chat B: add a banner view"
    static let promptA3 = "Chat A again: make the count text even bigger"
    static let timeout: Duration = .seconds(600)
    static let poll: Duration = .milliseconds(250)

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let device: String
        let osVersion: String
        let requestOutcomes: [String]
        let chatTitles: [String]
        let backendRequests: Int
    }

    /// What phase 1 leaves for phase 2 (the thread of A after request 2 sits beside it).
    struct Phase1: Codable {
        let projectID: UUID
        let chatAID: UUID
        let chatBID: UUID
        let filesAfterA2: FileStateRecord
        let filesAfterB: FileStateRecord
        let outcomesB: [String]
        let bMessageCount: Int
        let backendRequests: Int
    }

    struct FileStateRecord: Codable {
        let order: [String]
        let hashes: [String: String]
        init(_ state: AgentChatHistoryE2EVerdict.FileState) { order = state.order; hashes = state.hashes }
        var state: AgentChatHistoryE2EVerdict.FileState { .init(order: order, hashes: hashes) }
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
                                    model: ProjectBuildModel) -> AgentChatHistoryE2EScenario? {
        guard args.contains(flag) else { return nil }
        return AgentChatHistoryE2EScenario(store: store, documents: documents, model: model, isResume: args.contains(resumeFlag))
    }

    private init(store: ProjectStore, documents: URL, model: ProjectBuildModel, isResume: Bool) {
        self.isResume = isResume
        backend = ScriptedBackend(isResume ? Script.resumeSteps : Script.steps)
        self.store = store
        buildModel = model
        output = documents.appendingPathComponent("agent-chat-history-e2e")
        runsRoot = documents.appendingPathComponent("runs")
        let fm = FileManager.default
        if !isResume {
            try? fm.removeItem(at: output)
            for stale in store.list().projects where stale.name == Self.projectName { try? store.delete(stale.id) }
        }
        do { try fm.createDirectory(at: output, withIntermediateDirectories: true) } catch { setupError = "\(error)" }
        Task { await self.run() }
    }

    /// The real build pipeline with no app launches: this scenario is about chats, not the guest.
    lazy var kit: AgentKit = AgentKit(
        makeBackend: { [unowned self] _, _ in backend },
        makeBuilder: { [unowned self] in BuildOnly(inner: AgentBuildAdapter(model: buildModel)) },
        launch: {},
        runsRoot: runsRoot)

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    // MARK: Flow

    private func run() async {
        if let setupError { return finishWithFailure("setup failed: \(setupError)") }
        do {
            if isResume { try await reopenAndFinish() } else { try await buildTwoChatsAndPark() }
        } catch {
            finishWithFailure("scenario failed: \(error)")
        }
    }

    private func finishWithFailure(_ reason: String) {
        write(nil, extra: [reason], titles: [])
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }

    private func buildTwoChatsAndPark() async throws {
        let project = try store.create(name: Self.projectName)
        let session = kit.makeChat(project: project, store: store, settings: settings)

        for prompt in Self.promptsA { try await sendAndWait(session, prompt) }
        let chatAID = try require(session.chat.chatID, "chat A's id")
        let filesAfterA2 = try fileState(project)
        let threadA = try require(session.chat.thread, "chat A's thread")
        try AgentThreadCodec.encode(threadA).write(to: output.appendingPathComponent("thread-a-after-2.json"))
        try await wait(Self.timeout, "chat A's title") { session.chat.activeMeta?.title != nil }

        session.newChat()
        guard session.lastError == nil, session.chats.map(\.id) == [chatAID] else {
            throw Failure("New Chat: \(session.lastError ?? "chat A isn't the only archived chat")")
        }
        try await sendAndWait(session, Self.promptB)
        let chatBID = try require(session.chat.chatID, "chat B's id")
        let outcomesB = session.chat.thread?.requests.map(\.outcome) ?? []
        let bMessages = session.chat.thread?.messages.count ?? 0
        let filesAfterB = try fileState(project)
        try await wait(Self.timeout, "chat B's title") { session.chat.activeMeta?.title != nil }

        let phase1 = Phase1(projectID: project.id, chatAID: chatAID, chatBID: chatBID, filesAfterA2: .init(filesAfterA2),
                            filesAfterB: .init(filesAfterB), outcomesB: outcomesB, bMessageCount: bMessages,
                            backendRequests: backend.requests.count)
        try JSONEncoder().encode(phase1).write(to: output.appendingPathComponent("phase1.json"))
        FileManager.default.createFile(atPath: output.appendingPathComponent("PARKED").path, contents: Data())
        // Parked: the shell script terminates the app here and relaunches it with the resume flag.
        while true { try await Task.sleep(for: .seconds(3_600)) }
    }

    private func reopenAndFinish() async throws {
        let phase1 = try JSONDecoder().decode(Phase1.self, from: Data(contentsOf: output.appendingPathComponent("phase1.json")))
        let threadA = try AgentThreadCodec.decode(Data(contentsOf: output.appendingPathComponent("thread-a-after-2.json")))
        let project = try require(try? store.load(phase1.projectID), "the project saved by phase 1")
        let session = kit.makeChat(project: project, store: store, settings: settings)
        session.load()
        guard session.chat.chatID == phase1.chatBID else { throw Failure("after the relaunch the active chat isn't B") }

        session.reopen(phase1.chatAID)
        let filesBeforeA3 = try fileState(project)
        try await sendAndWait(session, Self.promptA3)
        let filesAfterA3 = try fileState(project)
        let url = AgentChat.threadURL(store: store, projectID: project.id)
        let activeThread = try? AgentThreadCodec.decode(AgentThreadCodec.read(from: url))
        let first = backend.requests.first
        let outcomesA = session.chat.thread?.requests.map(\.outcome) ?? []

        session.undo()
        let filesAfterUndo = try fileState(project)
        try? FileManager.default.copyItem(at: url, to: output.appendingPathComponent("thread.json"))

        let chats = session.chats.map { entry in
            AgentChatHistoryE2EVerdict.Chat(id: entry.id, title: entry.meta.title, titleSource: entry.meta.titleSource,
                                            requestCount: entry.meta.requestCount, isCurrent: entry.isCurrent)
        }
        let observation = AgentChatHistoryE2EVerdict.Observation(
            chatAID: phase1.chatAID, chatBID: phase1.chatBID, promptA: Self.promptsA[0], promptB: Self.promptB, chats: chats,
            requestOutcomesA: outcomesA, requestOutcomesB: phase1.outcomesB, activeChatID: session.chat.chatID,
            activeRequestCount: activeThread?.requests.count ?? 0, filesAfterA2: phase1.filesAfterA2.state,
            filesAfterB: phase1.filesAfterB.state, filesBeforeA3: filesBeforeA3, filesAfterA3: filesAfterA3,
            filesAfterUndo: filesAfterUndo, threadAfterA2: threadA, activeThreadAfterA3: activeThread,
            thirdRequestFirstSend: first?.messages, thirdRequestSystem: first?.system,
            archivedB: archivedObservation(of: phase1.chatBID, project: project), expectedBMessageCount: phase1.bMessageCount,
            sessionLastError: session.lastError)
        write(observation, extra: [], titles: chats.map { $0.title ?? "-" }, backendRequests: phase1.backendRequests + backend.requests.count)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }

    /// B's folder under `agent/history/`, read straight from disk.
    private func archivedObservation(of id: UUID, project: Project) -> AgentChatHistoryE2EVerdict.ArchivedChat? {
        let folder = store.directory(project.id).appendingPathComponent("agent/history/\(id.uuidString)")
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("thread.json")),
              let thread = try? AgentThreadCodec.decode(data) else { return nil }
        let snapshots = (try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("snapshots").path)) ?? []
        return .init(requestCount: thread.requests.count, messageCount: thread.messages.count, snapshotCount: snapshots.count)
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
        try await wait(Self.timeout, "the request \"\(prompt)\" to finish") { !session.isRunning }
        if let error = session.lastError { throw Failure("the request \"\(prompt)\" failed: \(error)") }
    }

    private func wait(_ limit: Duration, _ what: String, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure("timed out waiting for \(what)") }
            try? await Task.sleep(for: Self.poll)
        }
    }

    private func fileState(_ project: Project) throws -> AgentChatHistoryE2EVerdict.FileState {
        let order = try store.load(project.id).fileOrder
        var contents: [String: String] = [:]
        for name in order { contents[name] = try store.read(file: name, in: project.id) }
        return .init(order: order, hashes: FileHashes.compute(contents))
    }

    private func write(_ observation: AgentChatHistoryE2EVerdict.Observation?, extra: [String], titles: [String],
                       backendRequests: Int? = nil) {
        var verdict: (pass: Bool, reasons: [String]) = (false, [])
        if let observation { verdict = AgentChatHistoryE2EVerdict.evaluate(observation) }
        let reasons = extra + verdict.reasons
        let result = Result(pass: observation != nil && reasons.isEmpty, reasons: reasons, device: UIDevice.current.model,
                            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                            requestOutcomes: observation?.requestOutcomesA ?? [], chatTitles: titles,
                            backendRequests: backendRequests ?? backend.requests.count)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("agent-chat-history-e2e.json")) }
        try? buildModel.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
    }
}

/// Builds through the real pipeline and nothing else: the chat launches no app after a request.
private struct BuildOnly: AgentBuilding {
    let inner: AgentBuildAdapter
    func build(projectID: UUID) async -> AgentBuildResult { await inner.build(projectID: projectID) }
}

/// The scripted agent: write and build, then end the turn, for each request.
private enum Script {
    static let appSwift = """
    import SwiftUI

    @main
    struct AgentChatHistoryE2EApp: App {
        var body: some Scene {
            WindowGroup { ContentView() }
        }
    }

    """

    static func contentView(font: String) -> String {
        """
        import SwiftUI

        struct ContentView: View {
            @State private var count = 0

            var body: some View {
                Button("Plus \\(count)") { count += 1 }
                    .font(.\(font))
            }
        }

        """
    }

    static let banner = """
    import SwiftUI

    struct Banner: View {
        var body: some View { Text("Chat B was here") }
    }

    """

    /// A request 1 and 2, then B's request.
    static let steps: [ScriptedBackend.Step] = [
        turn([write("w1", "App.swift", appSwift), write("w2", "ContentView.swift", contentView(font: "body")), build("b1")]),
        done("Done: the counter builds."),
        turn([write("w3", "ContentView.swift", contentView(font: "title")), build("b2")]),
        done("Done: the text is bigger."),
        turn([write("w4", "Banner.swift", banner), build("b3")]),
        done("Done: the banner is added."),
    ]

    /// Phase 2: A's third request.
    static let resumeSteps: [ScriptedBackend.Step] = [
        turn([write("w5", "ContentView.swift", contentView(font: "largeTitle")), build("b4")]),
        done("Done: the text is even bigger."),
    ]

    private static func turn(_ content: [ContentBlock]) -> ScriptedBackend.Step {
        .turn(AgentTurn(content: content, stopReason: .toolUse, usage: TokenUsage(input: 1_000, output: 300, cacheRead: 2_000),
                        servedModel: DemoModelID.opus))
    }

    private static func done(_ text: String) -> ScriptedBackend.Step {
        .turn(AgentTurn(content: [.text(text)], stopReason: .endTurn, usage: TokenUsage(input: 1_200, output: 24, cacheRead: 2_400),
                        servedModel: DemoModelID.opus))
    }

    private static func write(_ id: String, _ name: String, _ contents: String) -> ContentBlock {
        let input = JSONValue.object(["name": .string(name), "contents": .string(contents)])
        return .toolUse(id: id, name: "write_file", input: input, rawInput: input.serialized())
    }

    private static func build(_ id: String) -> ContentBlock {
        .toolUse(id: id, name: "build", input: JSONValue.object([JSONValue.Member]()), rawInput: "{}")
    }
}
#endif
