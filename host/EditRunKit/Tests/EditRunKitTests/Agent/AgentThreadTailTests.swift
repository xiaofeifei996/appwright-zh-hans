import Testing
import Foundation
@testable import EditRunKit

private func use(_ id: String, _ name: String, _ json: String = "{}") -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private let askInput = #"{"questions":[{"id":"q1","question":"Theme?","options":["Light","Dark"],"allow_text":false}]}"#

private func pending(first: Int = 0, askRounds: Int = 1) -> AgentPendingRequest {
    AgentPendingRequest(
        index: 0, prompt: "a tracker", firstMessageIndex: first, startedAt: Date(timeIntervalSince1970: 500),
        progress: .init(turns: 2, builds: 1, askRounds: askRounds, usage: TokenUsage(input: 7, output: 3),
                        knownCostUSD: 0.25, servedModels: ["m"],
                        log: [AgentLogEntry(id: 0, kind: .fileWritten(name: "A.swift", bytes: 4)),
                              AgentLogEntry(id: 1, kind: .askedQuestions(count: 1))], wallTimeSeconds: 8))
}

private func thread(tail: [ContentBlock], pending request: AgentPendingRequest?) -> AgentThread {
    AgentThread(model: "m", messages: [
        AgentMessage(role: .user, content: [.text("Build this")]),
        AgentMessage(role: .assistant, content: tail),
    ], pendingRequest: request)
}

private func notRunResults(_ thread: AgentThread) -> [(id: String, isError: Bool, text: String)] {
    (thread.messages.last?.content ?? []).compactMap { block in
        if case .toolResult(let id, let text, let isError, _, _) = block { (id, isError, text) } else { nil }
    }
}

@Suite struct AgentThreadTailTests {
    @Test func aCleanThreadIsUnchanged() {
        let clean = AgentThread(model: "m", messages: [AgentMessage(role: .user, content: [.text("hi")]),
                                                       AgentMessage(role: .assistant, content: [.text("ok")])])
        let (resolved, resume) = clean.resolvingTail()
        #expect(resolved == clean && resume == nil)
    }

    @Test func aTrailingAskWithAPendingRecordIsResumable() {
        let waiting = thread(tail: [.text("let me ask"), use("a1", "ask_user", askInput)], pending: pending())
        let (resolved, resume) = waiting.resolvingTail()
        #expect(resolved == waiting)
        #expect(resume == .question(AgentQuestionBatch(toolUseID: "a1", questions: [
            AgentQuestion(id: "q1", question: "Theme?", options: ["Light", "Dark"], allowText: false)])))
    }

    @Test func otherDanglingToolCallsAreClosedAsNotRunAndTheThreadStaysValid() throws {
        let dangling = thread(tail: [use("w1", "write_file", #"{"name":"A.swift","contents":"x"}"#), use("b1", "build")],
                              pending: nil)
        let (resolved, resume) = dangling.resolvingTail()
        #expect(resume == nil)
        #expect(notRunResults(resolved).map(\.id) == ["w1", "b1"])
        #expect(notRunResults(resolved).allSatisfy { $0.isError && $0.text == AgentRunner.notRun })
        #expect(try AgentThreadCodec.decode(AgentThreadCodec.encode(resolved)) == resolved)
    }

    @Test func aTrailingAskWithoutAPendingRecordIsClosed() {
        let (resolved, resume) = thread(tail: [use("a1", "ask_user", askInput)], pending: nil).resolvingTail()
        #expect(resume == nil)
        #expect(notRunResults(resolved).map(\.id) == ["a1"])
    }

    @Test func anAskWithInvalidInputIsClosedAndItsRequestSummarised() {
        let (resolved, resume) = thread(tail: [use("a1", "ask_user", #"{"questions":[]}"#)], pending: pending())
            .resolvingTail()
        #expect(resume == nil && resolved.pendingRequest == nil)
        #expect(notRunResults(resolved).map(\.id) == ["a1"])
        #expect(resolved.requests.count == 1)
    }

    @Test func anAskSharingItsTurnWithAnotherCallIsClosed() {
        let mixed = thread(tail: [use("w1", "list_files"), use("a1", "ask_user", askInput)], pending: pending())
        let (resolved, resume) = mixed.resolvingTail()
        #expect(resume == nil)
        #expect(notRunResults(resolved).map(\.id) == ["w1", "a1"])
    }

    @Test func aPendingRecordPointingPastTheMessagesIsClosed() {
        let (resolved, resume) = thread(tail: [use("a1", "ask_user", askInput)], pending: pending(first: 2)).resolvingTail()
        #expect(resume == nil && resolved.pendingRequest == nil)
        #expect(resolved.requests.count == 1)
    }

    @Test func aPendingRecordWithNoTailBecomesACancelledSummary() throws {
        let stale = AgentThread(model: "m", messages: [AgentMessage(role: .user, content: [.text("hi")]),
                                                       AgentMessage(role: .assistant, content: [.text("ok")])],
                                pendingRequest: pending())
        let (resolved, resume) = stale.resolvingTail()
        #expect(resume == nil && resolved.pendingRequest == nil)
        #expect(resolved.messages == stale.messages)
        let summary = try #require(resolved.requests.first)
        #expect(summary.index == 0 && summary.prompt == "a tracker" && summary.firstMessageIndex == 0)
        #expect(summary.outcome == "cancelled")
        #expect(summary.usage == TokenUsage(input: 7, output: 3) && summary.costUSD == 0.25)
        #expect(summary.filesChanged == ["A.swift"])
        #expect(summary.log == stale.pendingRequest?.progress.log)
        #expect(summary.startedAt == Date(timeIntervalSince1970: 500) && summary.wallTimeSeconds == 8)
    }

    @Test func aSummaryOfAnUnpricedRequestHasNoCost() throws {
        var request = pending()
        request.progress.hasUnpricedTurn = true
        let stale = AgentThread(model: "m", messages: [AgentMessage(role: .user, content: [.text("hi")])],
                                pendingRequest: request)
        #expect(stale.resolvingTail().thread.requests.first?.costUSD == nil)
    }

    // MARK: Paused for the foreground

    private func pausedPending(_ waiting: AgentPause, first: Int = 0) -> AgentPendingRequest {
        var request = pending(first: first)
        request.waitingFor = waiting
        return request
    }
    private func partial(_ id: String, _ text: String = "ok") -> AgentPartialResult {
        AgentPartialResult(toolUseID: id, text: text, isError: false)
    }
    private let writeInput = #"{"name":"A.swift","contents":"x"}"#

    @Test func aTrailingRunWithItsPartialResultsIsResumable() {
        let paused = thread(tail: [use("w1", "write_file", writeInput), use("b1", "build"), use("r1", "run")],
                            pending: pausedPending(.run(toolUseID: "r1", partialResults: [partial("w1"), partial("b1")])))
        let (resolved, resume) = paused.resolvingTail()
        #expect(resolved == paused)
        #expect(resume == .run(toolUseID: "r1", partialResults: [partial("w1"), partial("b1")]))
    }

    @Test func aRunFollowedByAnotherCallInTheSameTurnIsResumable() {
        let paused = thread(tail: [use("r1", "run"), use("l1", "list_files")],
                            pending: pausedPending(.run(toolUseID: "r1", partialResults: [])))
        #expect(paused.resolvingTail().resume == .run(toolUseID: "r1", partialResults: []))
    }

    @Test func aRunRecordWhoseCallIsNotInTheTailIsClosedKeepingTheRealResults() {
        let stale = thread(tail: [use("w1", "write_file", writeInput), use("b1", "build")],
                           pending: pausedPending(.run(toolUseID: "gone", partialResults: [partial("w1", "wrote it")])))
        let (resolved, resume) = stale.resolvingTail()
        #expect(resume == nil && resolved.pendingRequest == nil && resolved.requests.count == 1)
        let answers = notRunResults(resolved)
        #expect(answers.map(\.id) == ["w1", "b1"])
        #expect(answers[0].text == "wrote it" && !answers[0].isError)
        #expect(answers[1].text == AgentRunner.notRun && answers[1].isError)
    }

    @Test func aRunRecordOverANonRunCallIsClosed() {
        let wrong = thread(tail: [use("r1", "list_files")], pending: pausedPending(.run(toolUseID: "r1", partialResults: [])))
        #expect(wrong.resolvingTail().resume == nil)
    }

    @Test func closingAReloadedRunPauseAnswersTheRunWithNotRunAndKeepsThePartialResults() throws {
        let paused = thread(tail: [use("w1", "write_file", writeInput), use("r1", "run")],
                            pending: pausedPending(.run(toolUseID: "r1", partialResults: [partial("w1", "wrote it")])))
        let closed = paused.closingOpenCalls()
        #expect(notRunResults(closed).map(\.text) == ["wrote it", AgentRunner.notRun])
        #expect(try AgentThreadCodec.decode(AgentThreadCodec.encode(closed)) == closed)
    }

    @Test func aFinalCheckPauseAfterTheClosingMessageIsResumable() {
        let paused = thread(tail: [.text("All done.")], pending: pausedPending(.finalCheck))
        let (resolved, resume) = paused.resolvingTail()
        #expect(resolved == paused && resume == .finalCheck)
    }

    @Test func aFinalCheckRecordOverAToolCallTailIsClosed() {
        let wrong = thread(tail: [use("b1", "build")], pending: pausedPending(.finalCheck))
        let (resolved, resume) = wrong.resolvingTail()
        #expect(resume == nil && resolved.pendingRequest == nil)
    }

    @Test func aFinalCheckRecordPointingPastTheMessagesIsClosed() {
        let wrong = thread(tail: [.text("All done.")], pending: pausedPending(.finalCheck, first: 2))
        #expect(wrong.resolvingTail().resume == nil)
    }
}
