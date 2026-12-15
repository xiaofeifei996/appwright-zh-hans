import Testing
import Foundation
@testable import EditRunKit

private final class CountingBuilder: AgentBuilding, @unchecked Sendable {
    private let lock = NSLock()
    private var builds = 0
    var buildCount: Int { lock.lock(); defer { lock.unlock() }; return builds }
    func build(projectID: UUID) async -> AgentBuildResult { lock.lock(); builds += 1; lock.unlock(); return .succeeded }
}

private func turn(_ blocks: [ContentBlock], _ stop: StopReason) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: stop, usage: TokenUsage(input: 10, output: 5), servedModel: "claude-sonnet-5-5"))
}
private func say(_ text: String) -> ScriptedBackend.Step { turn([.text(text)], .endTurn) }
private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private let write = turn([call("w", "write_file", #"{"name":"ContentView.swift","contents":"// v"}"#)], .toolUse)
private let build = turn([call("b", "build", "{}")], .toolUse)
private let readFile = turn([call("r", "read_file", #"{"name":"ContentView.swift"}"#)], .toolUse)
private let setIcon = turn([call("i", "set_app_icon", #"{"name":"Notes","symbol":"star","tint":"blue"}"#)], .toolUse)
private let fail: ScriptedBackend.Step = .failure(AgentError.http(status: 500, body: "server broke"))
private let model = "claude-sonnet-5-5"

@MainActor
private struct Rig {
    let store: ProjectStore
    let project: Project
    let builder = CountingBuilder()

    init() throws {
        store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("RepliesTests-\(UUID().uuidString)"))
        project = try store.create(name: "T")
    }

    func chat(_ steps: [ScriptedBackend.Step]) -> (AgentChat, ScriptedBackend) {
        let backend = ScriptedBackend(steps)
        return (AgentChat(store: store, projectID: project.id, builder: builder, isKnownSymbol: { _ in true },
                          backend: { _ in backend }, clock: { Date(timeIntervalSince1970: 9_000) }), backend)
    }
}

private func texts(_ message: AgentMessage) -> [String] {
    message.content.compactMap { if case .text(let t) = $0 { t } else { nil } }
}

@MainActor @Suite struct AgentRepliesTests {
    // MARK: Text-only answers

    @Test func aTextOnlyEndTurnWithNoWritesIsAnAnswerWithoutABuildOrANudge() async throws {
        let rig = try Rig()
        let (chat, backend) = rig.chat([say("It has no dark mode yet.")])
        let summary = try await chat.send("What is the app missing?", model: model)

        #expect(summary.outcome == "answered")
        #expect(rig.builder.buildCount == 0 && backend.requests.count == 1)
        #expect(chat.thread?.messages.flatMap(texts).contains { $0.contains(AgentRunner.nudge) } == false)
        #expect(chat.currentRunner?.outcome == .answered)
    }

    @Test func readingFilesBeforeAnsweringIsStillAnAnswer() async throws {
        let rig = try Rig()
        let (chat, backend) = rig.chat([readFile, say("It shows one screen.")])
        let summary = try await chat.send("Describe the app", model: model)
        #expect(summary.outcome == "answered" && backend.requests.count == 2 && rig.builder.buildCount == 0)
    }

    @Test func aWriteWithoutABuildIsStillNudged() async throws {
        let rig = try Rig()
        let (chat, backend) = rig.chat([write, say("Changed it."), build, say("Built.")])
        let summary = try await chat.send("Make it blue", model: model)

        #expect(summary.outcome == "succeeded" && rig.builder.buildCount == 1)
        let nudged = try #require(backend.requests[2].messages.last)
        #expect(texts(nudged) == [AgentRunner.nudge])
    }

    @Test func aWriteThatNeverGetsBuiltStillEndsWithoutABuild() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([write, say("Changed it."), say("Still done.")])
        let summary = try await chat.send("Make it blue", model: model)
        #expect(summary.outcome == "ended_without_build" && rig.builder.buildCount == 0)
    }

    @Test func changingTheIconCountsAsChangingTheProject() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([setIcon, say("Done."), say("Done again.")])
        let summary = try await chat.send("Give it a star icon", model: model)
        #expect(summary.outcome == "ended_without_build")
    }

    @Test func anEndTurnWithNoTextIsNotAnAnswer() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([turn([], .endTurn), say("")])
        let summary = try await chat.send("Hmm", model: model)
        #expect(summary.outcome == "ended_without_build")
    }

    @Test func anAnswerIsNotRetryable() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([say("Just text.")])
        try await chat.send("Question", model: model)
        #expect(!chat.canRetry && chat.thread?.failedRequest == nil)
    }

    @Test func aRetriedRequestCanEndAsAnAnswer() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([fail, say("Here is the answer.")])
        let failed = try await chat.send("Question", model: model)
        #expect(failed.outcome == "api_error" && chat.canRetry)

        let summary = try await chat.retryFailed()
        #expect(summary.outcome == "answered" && summary.index == 0 && !chat.canRetry)
    }

    @Test func aQuestionAfterABuildInTheSameChatIsStillAnAnswer() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([write, build, say("Built."), say("Because SwiftUI.")])
        let first = try await chat.send("Build it", model: model)
        let second = try await chat.send("Why did you use a Button?", model: model)
        #expect(first.outcome == "succeeded" && second.outcome == "answered")
    }

    // MARK: Replies

    @Test func eachRequestsReplyIsItsOwnFinalAssistantText() async throws {
        let rig = try Rig()
        let (chat, _) = rig.chat([write, build, say("Built the counter."), say("It has **one** screen.\n\n- a button")])
        let first = try await chat.send("Build a counter", model: model)
        let second = try await chat.send("What does it show?", model: model)
        let thread = try #require(chat.thread)

        #expect(thread.reply(for: first) == "Built the counter.")
        #expect(thread.reply(for: second) == "It has **one** screen.\n\n- a button")
    }

    @Test func aReplyJoinsTheTextBlocksOfTheFinalMessageOnly() {
        var thread = AgentThread.new(model: model).appendingUserText("q")
        thread.messages.append(AgentMessage(role: .assistant, content: [.text("First "), .text("second")]))
        let summary = Self.summary(index: 0, firstMessageIndex: 0)
        #expect(thread.reply(for: summary) == "First \nsecond")
    }

    @Test func aRequestThatStoppedMidWorkHasNoReply() {
        var thread = AgentThread.new(model: model).appendingUserText("q")
        thread.messages.append(AgentMessage(role: .assistant, content: [.text("I'll look."), call("r", "read_file", "{}")]))
        thread.messages.append(AgentMessage(role: .user, content: [.toolResult(toolUseID: "r", text: "Not run", isError: true)]))
        #expect(thread.reply(for: Self.summary(index: 0, firstMessageIndex: 0)) == nil)
    }

    @Test func requestsSavedBeforeThisChangeShowTheirRepliesFromTheMessages() throws {
        // A thread as an older build wrote it: two requests, no reply stored anywhere but the messages.
        var thread = AgentThread.new(model: model).appendingUserText("first")
        thread.messages.append(AgentMessage(role: .assistant, content: [.text("Reply one.")]))
        thread = thread.appendingUserText("second")
        thread.messages.append(AgentMessage(role: .assistant, content: [.text("Reply two.")]))
        thread.requests = [Self.summary(index: 0, firstMessageIndex: 0), Self.summary(index: 1, firstMessageIndex: 2)]

        let reloaded = try AgentThreadCodec.decode(AgentThreadCodec.encode(thread))
        #expect(reloaded.requests.map { reloaded.reply(for: $0) } == ["Reply one.", "Reply two."])
    }

    @Test func aBlankReplyIsNoReply() {
        var thread = AgentThread.new(model: model).appendingUserText("q")
        thread.messages.append(AgentMessage(role: .assistant, content: [.text("  \n")]))
        #expect(thread.reply(for: Self.summary(index: 0, firstMessageIndex: 0)) == nil)
    }

    private static func summary(index: Int, firstMessageIndex: Int) -> AgentRequestSummary {
        AgentRequestSummary(index: index, prompt: "p", firstMessageIndex: firstMessageIndex, outcome: "succeeded",
                            outcomeDetail: nil, usage: TokenUsage(), costUSD: nil, filesChanged: [], log: [],
                            startedAt: Date(timeIntervalSince1970: 0), wallTimeSeconds: 0)
    }

    // MARK: Presentation and prompt

    @Test func theAnswerOutcomeIsANeutralAnswerCardLiveAndSaved() {
        let live = AgentOutcomeSummary(.answered, caps: .init())
        let saved = AgentRequestOutcome(label: "answered", detail: nil)
        #expect(live.title == "Answer" && live.symbol == "text.bubble" && live.tone == .neutral && !live.launches)
        #expect(saved.title == live.title && saved.symbol == live.symbol && saved.tone == live.tone)
    }

    @Test func theAnswerOutcomeCountsAsDoneForTheLiveActivity() {
        #expect(AgentActivityMapping.activityPhase(.finished(.answered), pause: nil) == .done)
    }

    @Test func thePromptTellsTheModelToAnswerQuestionsInTextWithoutBuilding() {
        let prompt = AgentPrompt.system
        #expect(prompt.contains("Questions, explanations, opinions and planning get a text answer"))
        #expect(prompt.contains("without writing files or calling build"))
        #expect(prompt.contains("Only build when the user asks for a change"))
        #expect(prompt.contains("end your turn with a short text summary"))
    }
}
