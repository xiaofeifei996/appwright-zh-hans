#if DEBUG
import EditRunKit
import Foundation
import UIKit

/// Simulator scenario (`-agent-chat-review-e2e`): a fresh-context review of a finished request, then Fix these, through
/// `AgentChatSession` with a `ScriptedBackend` (agent and reviewer), the real tools and the real `BuildService`. No
/// network and no key.
///
/// Request 1 is a question the agent answers. Request 2 rewrites ContentView.swift and builds. The scripted reviewer reads
/// the file and reports two findings. The scenario deselects one and presses Fix these, which must start request 3 with
/// only the other finding. The verdict (`AgentChatReviewE2EVerdict`) checks what the reviewer was sent and offered, that
/// the review left the files alone and survived a reload, and what Fix these asked for.
/// Results: `Documents/agent-chat-review-e2e/agent-chat-review-e2e.json`, then `DONE`.
@MainActor
final class AgentChatReviewE2EScenario: ScriptedScenario {
    static let flag = "-agent-chat-review-e2e"
    static let projectName = "Agent Chat Review E2E"
    static let question = "What does this app show right now?"
    static let questionReply = "REPLY-ONE-PHRASE: it shows a single greeting."
    static let change = "Make the greeting a big blue title"
    static let summary = "The greeting is now a large blue title."
    static let keptProblem = "The title doesn't scale with Dynamic Type."
    static let droppedProblem = "The greeting has no accessibility label."
    static let timeout: Duration = .seconds(600)
    static let poll: Duration = .milliseconds(250)

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let device: String
        let osVersion: String
        let outcomes: [String]
        let backendRequests: Int
        let reviewerFirstMessage: String
        let fixPrompt: String?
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
                                    model: ProjectBuildModel) -> AgentChatReviewE2EScenario? {
        guard args.contains(flag) else { return nil }
        return AgentChatReviewE2EScenario(store: store, documents: documents, model: model)
    }

    private init(store: ProjectStore, documents: URL, model: ProjectBuildModel) {
        self.store = store
        buildModel = model
        output = documents.appendingPathComponent("agent-chat-review-e2e")
        runsRoot = documents.appendingPathComponent("runs")
        let fm = FileManager.default
        try? fm.removeItem(at: output)
        for stale in store.list().projects where stale.name == Self.projectName { try? store.delete(stale.id) }
        do { try fm.createDirectory(at: output, withIntermediateDirectories: true) } catch { setupError = "\(error)" }
        Task { await self.run() }
    }

    /// The real build pipeline with no app launches: this scenario is about reviews, not the guest.
    lazy var kit: AgentKit = AgentKit(
        makeBackend: { [unowned self] _, _ in backend },
        makeBuilder: { [unowned self] in BuildOnly(inner: AgentBuildAdapter(model: buildModel)) },
        launch: {},
        runsRoot: runsRoot)

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    // MARK: Flow

    private func run() async {
        if let setupError { return finish(nil, reasons: ["setup failed: \(setupError)"]) }
        do { try await reviewThenFix() } catch { finish(nil, reasons: ["scenario failed: \(error)"]) }
    }

    private func reviewThenFix() async throws {
        let project = try store.create(name: Self.projectName)
        let session = kit.makeChat(project: project, store: store, settings: settings)

        try await sendAndWait(session, Self.question)
        try await sendAndWait(session, Self.change)
        let reviewed = try require(session.chat.thread?.requests.last, "the change request")
        let buttonBefore = Self.name(session.reviewState(of: reviewed))
        let filesBefore = try fileHashes(project)
        let callsBeforeReview = backend.requests.count

        session.review(reviewed.index)
        try await waitUntil("the review to finish") { !session.isReviewing }
        let filesAfter = try fileHashes(project)
        let afterReview = try require(session.chat.thread?.requests.last, "the reviewed request")
        let findings = afterReview.review?.findings ?? []
        let buttonAfter = Self.name(session.reviewState(of: afterReview))
        let reloaded = try AgentThreadCodec.decode(AgentThreadCodec.read(from: AgentChat.threadURL(store: store, projectID: project.id)))
        let reviewerRequest = try require(backend.requests.dropFirst(callsBeforeReview).first, "the reviewer's first request")
        let reviewerText = reviewerRequest.messages.flatMap(\.content).compactMap { block -> String? in
            if case .text(let text) = block { text } else { nil }
        }.joined(separator: "\n")
        if let error = session.reviewErrors[reviewed.index] { throw Failure("the review failed: \(error)") }

        // Deselect the finding about the accessibility label; Fix these sends the other one.
        let keptPosition = try require(findings.firstIndex { $0.problem == Self.keptProblem }, "the kept finding")
        session.fixReviewFindings(of: afterReview, selected: [keptPosition])
        try await waitUntil("the fix request to finish") { !session.isRunning }
        let thread = try require(session.chat.thread, "the thread")

        let observation = AgentChatReviewE2EVerdict.Observation(
            requestOutcomes: thread.requests.map(\.outcome), buttonBeforeReview: buttonBefore, buttonAfterReview: buttonAfter,
            findingsReturned: findings.count, findingsReloaded: reloaded.requests.last { $0.index == reviewed.index }?.review?.findings.count ?? 0,
            reviewerMessageCount: reviewerRequest.messages.count, reviewerFirstMessage: reviewerText,
            reviewerToolNames: reviewerRequest.tools.map(\.name),
            leakedPhrases: [Self.question, Self.questionReply, "REPLY-ONE-PHRASE"].filter { reviewerText.contains($0) },
            filesBeforeReview: filesBefore, filesAfterReview: filesAfter,
            fixPrompt: thread.requests.count > 2 ? thread.requests[2].prompt : nil,
            keptProblem: Self.keptProblem, droppedProblem: Self.droppedProblem, intent: Self.change,
            sessionLastError: session.lastError)
        try? FileManager.default.copyItem(at: AgentChat.threadURL(store: store, projectID: project.id),
                                          to: output.appendingPathComponent("thread.json"))
        finish(observation, reasons: [])
    }

    // MARK: Helpers

    private struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func name(_ state: AgentReviewButtonState) -> String {
        switch state {
        case .hidden: "hidden"
        case .review: "review"
        case .reviewAgain: "reviewAgain"
        case .running: "running"
        }
    }

    private func require<T>(_ value: T?, _ what: String) throws -> T {
        guard let value else { throw Failure("missing \(what)") }
        return value
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + Self.timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure("timed out waiting for \(what)") }
            try? await Task.sleep(for: Self.poll)
        }
    }

    private func sendAndWait(_ session: AgentChatSession, _ prompt: String) async throws {
        session.send(prompt)
        try await waitUntil("\"\(prompt)\"") { !session.isRunning }
        if let error = session.lastError { throw Failure("the request \"\(prompt)\" failed: \(error)") }
    }

    private func fileHashes(_ project: Project) throws -> [String: String] {
        var contents: [String: String] = [:]
        for name in try store.load(project.id).fileOrder { contents[name] = try store.read(file: name, in: project.id) }
        return FileHashes.compute(contents)
    }

    private func finish(_ observation: AgentChatReviewE2EVerdict.Observation?, reasons extra: [String]) {
        var reasons = extra
        if let observation { reasons += AgentChatReviewE2EVerdict.evaluate(observation).reasons }
        let result = Result(pass: reasons.isEmpty && observation != nil, reasons: reasons, device: UIDevice.current.model,
                            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                            outcomes: observation?.requestOutcomes ?? [], backendRequests: backend.requests.count,
                            reviewerFirstMessage: observation?.reviewerFirstMessage ?? "", fixPrompt: observation?.fixPrompt)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(result) { try? data.write(to: output.appendingPathComponent("agent-chat-review-e2e.json")) }
        try? buildModel.log.write(to: output.appendingPathComponent("build-log.txt"), atomically: true, encoding: .utf8)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }
}

/// Builds through the real pipeline and nothing else: the chat launches no app after a request.
private struct BuildOnly: AgentBuilding {
    let inner: AgentBuildAdapter
    func build(projectID: UUID) async -> AgentBuildResult { await inner.build(projectID: projectID) }
}

/// The scripted agent and reviewer, in the order the scenario asks: an answer, a change, a review, a fix.
private enum Script {
    static let contentView = """
    import SwiftUI

    struct ContentView: View {
        var body: some View {
            Text("Hello").font(.system(size: 40, weight: .bold)).foregroundStyle(.blue)
        }
    }

    """
    static let fixedView = contentView.replacingOccurrences(of: ".system(size: 40, weight: .bold)", with: ".largeTitle.bold()")

    private static func turn(_ blocks: [ContentBlock], _ stop: StopReason, input: Int, output: Int) -> ScriptedBackend.Step {
        .turn(AgentTurn(content: blocks, stopReason: stop, usage: TokenUsage(input: input, output: output),
                        servedModel: DemoModelID.opus))
    }

    private static func call(_ id: String, _ name: String, _ fields: [String: JSONValue]) -> ContentBlock {
        let input = JSONValue.object(fields.sorted { $0.key < $1.key }.map { JSONValue.Member(key: $0.key, value: $0.value) })
        return .toolUse(id: id, name: name, input: input, rawInput: input.serialized())
    }

    private static func finding(_ severity: String, _ problem: String, _ fix: String) -> JSONValue {
        .object([.init(key: "severity", value: .string(severity)), .init(key: "file", value: .string("ContentView.swift")),
                 .init(key: "line", value: .int(5)), .init(key: "problem", value: .string(problem)),
                 .init(key: "fix", value: .string(fix))])
    }

    static let steps: [ScriptedBackend.Step] = [
        // Request 1: a question, answered in text.
        turn([.text(AgentChatReviewE2EScenario.questionReply)], .endTurn, input: 900, output: 30),
        // Request 2: the change.
        turn([call("w1", "write_file", ["name": .string("ContentView.swift"), "contents": .string(contentView)]),
              call("b1", "build", [:])], .toolUse, input: 1_400, output: 300),
        turn([.text(AgentChatReviewE2EScenario.summary)], .endTurn, input: 1_600, output: 20),
        // The review: read the file, then report two findings.
        turn([call("r1", "read_file", ["name": .string("ContentView.swift")])], .toolUse, input: 1_800, output: 40),
        turn([call("f1", "report_findings", ["findings": .array([
            finding("medium", AgentChatReviewE2EScenario.keptProblem, "Use a text style such as .largeTitle instead of a fixed size."),
            finding("low", AgentChatReviewE2EScenario.droppedProblem, "Add .accessibilityLabel to the Text."),
        ])])], .toolUse, input: 2_200, output: 120),
        // Fix these: request 3.
        turn([call("w2", "write_file", ["name": .string("ContentView.swift"), "contents": .string(fixedView)]),
              call("b2", "build", [:])], .toolUse, input: 2_400, output: 300),
        turn([.text("The title now uses the large title style.")], .endTurn, input: 2_600, output: 20),
    ]
}
#endif
