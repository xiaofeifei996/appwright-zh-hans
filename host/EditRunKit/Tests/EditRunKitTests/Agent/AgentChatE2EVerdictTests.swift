import Testing
import Foundation
@testable import EditRunKit

private func files(_ pairs: KeyValuePairs<String, String> = ["App.swift": "a", "ContentView.swift": "c1"],
                   order: [String] = ["App.swift", "ContentView.swift"]) -> AgentChatE2EVerdict.FileState {
    AgentChatE2EVerdict.FileState(order: order, hashes: FileHashes.compute(Dictionary(uniqueKeysWithValues: pairs.map { ($0.key, $0.value) })))
}

private let prompt1 = AgentMessage(role: .user, content: [.text("make a counter")])
private let reply1 = AgentMessage(role: .assistant, content: [.opaque(.object(["type": .string("thinking"), "signature": .string("s")])), .text("Done.")])
private let history = [prompt1, reply1]

private func thread(undoNote: Bool = true, requests: Int = 2) -> AgentThread {
    var thread = AgentThread.new(model: "claude-opus-5-5")
    thread.messages = history
    thread.requests = (0..<requests).map {
        AgentRequestSummary(index: $0, prompt: "p\($0)", firstMessageIndex: 0, outcome: "succeeded", outcomeDetail: nil,
                            usage: TokenUsage(), costUSD: nil, filesChanged: [], log: [], startedAt: Date(timeIntervalSince1970: 0),
                            wallTimeSeconds: 0)
    }
    return undoNote ? thread.appendingUserText(AgentChat.undoNote) : thread
}

private func observation(outcomes: [String] = ["succeeded", "succeeded"],
                         afterOne: AgentChatE2EVerdict.FileState = files(),
                         afterTwo: AgentChatE2EVerdict.FileState = files(["App.swift": "a", "ContentView.swift": "c2"]),
                         afterUndo: AgentChatE2EVerdict.FileState = files(),
                         threadAfterOne: [AgentMessage] = history,
                         // What the runner sends: request 1's thinking is left out (APIHistory), the rest is unchanged.
                         secondRequestFirstSend: [AgentMessage]? = APIHistory.compact(
                             history + [AgentMessage(role: .user, content: [.text("bigger")])], requestStart: history.count),
                         persisted: AgentThread? = thread(),
                         launches: Int = 3,
                         launchesAtRequest: [Int] = [],
                         lastError: String? = nil,
                         icon: AppIcon? = AgentChatE2EVerdict.expectedIcon,
                         name: String? = AgentChatE2EVerdict.expectedName,
                         question: AgentChatE2EVerdict.QuestionObservation? = nil,
                         runs: AgentChatE2EVerdict.RunObservation? = nil) -> AgentChatE2EVerdict.Observation {
    AgentChatE2EVerdict.Observation(requestOutcomes: outcomes, filesAfterRequest1: afterOne, filesAfterRequest2: afterTwo,
                                    filesAfterUndo: afterUndo, threadMessagesAfterRequest1: threadAfterOne,
                                    secondRequestFirstSend: secondRequestFirstSend, persistedThread: persisted,
                                    launchCount: launches, launchCountsAtLaunchRequest: launchesAtRequest,
                                    sessionLastError: lastError, iconAfterRequest1: icon, nameAfterRequest1: name, questions: question, runs: runs)
}

@Suite struct AgentChatE2EVerdictTests {
    @Test func aProjectThatKeptItsPlaceholderNameFails() {
        let v = AgentChatE2EVerdict.evaluate(observation(name: "Counter"))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("didn't rename") })
    }

    @Test func theExpectedFlowPasses() {
        let v = AgentChatE2EVerdict.evaluate(observation())
        #expect(v.pass)
        #expect(v.reasons.isEmpty)
    }

    @Test func theAgentMustHaveSetTheScriptedIcon() {
        #expect(!AgentChatE2EVerdict.evaluate(observation(icon: nil)).pass)
        let wrongTint = AppIcon(symbol: AgentChatE2EVerdict.expectedIcon.symbol, tint: .red)
        let wrongSymbol = AppIcon(symbol: "star.fill", tint: AgentChatE2EVerdict.expectedIcon.tint)
        for icon in [wrongTint, wrongSymbol] {
            let v = AgentChatE2EVerdict.evaluate(observation(icon: icon))
            #expect(!v.pass)
            #expect(v.reasons.contains { $0.contains("icon") })
        }
    }

    @Test(arguments: [["succeeded"], ["succeeded", "failed_builds"], ["api_error", "succeeded"], []] as [[String]])
    func failsUnlessBothRequestsSucceeded(outcomes: [String]) {
        let v = AgentChatE2EVerdict.evaluate(observation(outcomes: outcomes))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("request") })
    }

    @Test func failsIfUndoLeavesDifferentFileContents() {
        let v = AgentChatE2EVerdict.evaluate(observation(afterUndo: files(["App.swift": "a", "ContentView.swift": "c2"])))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("undo") && $0.contains("ContentView.swift") })
    }

    @Test func failsIfUndoLeavesADifferentFileOrder() {
        let v = AgentChatE2EVerdict.evaluate(observation(afterUndo: files(order: ["ContentView.swift", "App.swift"])))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("order") })
    }

    @Test func failsIfUndoLeavesAnExtraFile() {
        let v = AgentChatE2EVerdict.evaluate(observation(afterUndo: files(["App.swift": "a", "ContentView.swift": "c1", "Extra.swift": "x"],
                                                                         order: ["App.swift", "ContentView.swift", "Extra.swift"])))
        #expect(!v.pass)
    }

    @Test func failsIfRequestTwoChangedNothingSoUndoProvesNothing() {
        let v = AgentChatE2EVerdict.evaluate(observation(afterTwo: files()))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("request 2") && $0.contains("change") })
    }

    @Test func failsIfTheUndoNoteIsMissingFromThread() {
        let v = AgentChatE2EVerdict.evaluate(observation(persisted: thread(undoNote: false)))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("undo note") })
    }

    @Test func failsIfThreadFileCouldNotBeRead() {
        let v = AgentChatE2EVerdict.evaluate(observation(persisted: nil))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("thread.json") })
    }

    @Test func failsIfThreadDoesNotRecordBothRequests() {
        let v = AgentChatE2EVerdict.evaluate(observation(persisted: thread(requests: 1)))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("requests") })
    }

    @Test func failsIfRequestTwoDidNotCarryRequestOnesMessages() {
        let v = AgentChatE2EVerdict.evaluate(observation(secondRequestFirstSend: [AgentMessage(role: .user, content: [.text("bigger")])]))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("earlier messages") })
    }

    @Test func failsIfAnEarlierMessageWasAlteredOnTheWayBack() {
        let altered = [prompt1, AgentMessage(role: .assistant, content: [.text("Done!")]), AgentMessage(role: .user, content: [.text("x")])]
        #expect(!AgentChatE2EVerdict.evaluate(observation(secondRequestFirstSend: altered)).pass)
    }

    @Test func failsIfNoSecondRequestWasSent() {
        let v = AgentChatE2EVerdict.evaluate(observation(secondRequestFirstSend: nil))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("earlier messages") })
    }

    @Test(arguments: [0, 2, 4])
    func failsUnlessTheRunsAndFinalChecksAccountForEveryLaunch(count: Int) {
        // Request 1's run and final check, then request 2's final check.
        let v = AgentChatE2EVerdict.evaluate(observation(launches: count))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("launch") })
    }

    @Test func aLaunchAfterARequestEndedFails() {
        // The final check leaves the app open: a second launch from the chat would be the double launch.
        let v = AgentChatE2EVerdict.evaluate(observation(launchesAtRequest: [2]))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("after its request ended") })
    }

    @Test func aSessionErrorFails() {
        let v = AgentChatE2EVerdict.evaluate(observation(lastError: "The app built, but couldn't be launched"))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("couldn't be launched") })
    }

    @Test func reportsEveryProblemNotJustTheFirst() {
        let v = AgentChatE2EVerdict.evaluate(observation(outcomes: ["api_error", "api_error"], persisted: nil, launches: 0))
        #expect(v.reasons.count >= 3)
    }
}

// MARK: Questions (ask, kill, relaunch, resume)

private let askedQuestions = [
    AgentQuestion(id: "q1", question: "Which theme?", options: ["Light", "Dark"], allowText: false),
    AgentQuestion(id: "q2", question: "Name?", options: [], allowText: true),
]
private let firstAnswers = [AgentAnswer(questionID: "q1", choice: "Dark"), AgentAnswer(questionID: "q2", youDecide: true)]
private let secondAnswers = [AgentAnswer(questionID: "q1", choice: "Light"), AgentAnswer(questionID: "q2", text: "Tally")]

private func askUse(_ id: String) -> ContentBlock {
    let items = askedQuestions.map { q in
        JSONValue.object(["id": .string(q.id), "question": .string(q.question),
                          "options": .array(q.options.map { .string($0) }), "allow_text": .bool(q.allowText)])
    }
    let input = JSONValue.object(["questions": .array(items)])
    return .toolUse(id: id, name: "ask_user", input: input, rawInput: input.serialized())
}

private func answerMessage(_ id: String, _ answers: [AgentAnswer]) -> AgentMessage {
    AgentMessage(role: .user, content: [.toolResult(toolUseID: id, text: AskUser.result(for: askedQuestions, answers: answers), isError: false)])
}

private func turnLog(_ turns: ClosedRange<Int>) -> [AgentLogEntry] {
    turns.enumerated().map { AgentLogEntry(id: $0.offset, kind: .turnUsage(turn: $0.element, usage: TokenUsage(), costUSD: nil)) }
}

/// The thread as it stood when the app was killed during request 2's ask.
private let killedMessages: [AgentMessage] = [
    AgentMessage(role: .user, content: [.text("p0")]), AgentMessage(role: .assistant, content: [askUse("a1")]),
    answerMessage("a1", firstAnswers),
    AgentMessage(role: .assistant, content: [.opaque(.object(["type": .string("thinking"), "signature": .string("s")])), .text("Done 1.")]),
    AgentMessage(role: .user, content: [.text("p1")]), AgentMessage(role: .assistant, content: [askUse("a2")]),
]

private func killedThread(paused: Bool = true, index: Int = 1) -> AgentThread {
    var t = AgentThread.new(model: "claude-opus-5-5")
    t.messages = killedMessages
    t.requests = [askSummary(0, turns: 1...3)]
    if paused {
        t.pendingRequest = AgentPendingRequest(index: index, prompt: "p1", firstMessageIndex: 4,
                                               startedAt: Date(timeIntervalSince1970: 0), progress: .init(turns: 1))
    }
    return t
}

private func askSummary(_ index: Int, turns: ClosedRange<Int>, questions: [QuestionRound]? = [QuestionRound(asked: 2, answered: 1)],
                        first: Int = 0) -> AgentRequestSummary {
    AgentRequestSummary(index: index, prompt: "p\(index)", firstMessageIndex: first, outcome: "succeeded", outcomeDetail: nil,
                        usage: TokenUsage(), costUSD: nil, filesChanged: [], log: turnLog(turns),
                        startedAt: Date(timeIntervalSince1970: 0), wallTimeSeconds: 0, questions: questions)
}

/// The persisted thread after both requests and Undo.
private func askPersisted(requests: [AgentRequestSummary]? = nil, answersForSecond: [AgentAnswer]? = secondAnswers) -> AgentThread {
    var t = AgentThread.new(model: "claude-opus-5-5")
    t.messages = killedMessages + [answerMessage("a2", answersForSecond ?? []), AgentMessage(role: .assistant, content: [.text("Done 2.")])]
    t.requests = requests ?? [askSummary(0, turns: 1...3), askSummary(1, turns: 1...4, questions: [QuestionRound(asked: 2, answered: 2)], first: 4)]
    return t.appendingUserText(AgentChat.undoNote)
}

private func questions(threadAtKill: AgentThread? = killedThread(),
                       // Request 1's thinking is left out of what the resumed request 2 sends.
                       firstSend: [AgentMessage]? = APIHistory.compact(killedMessages + [answerMessage("a2", secondAnswers)], requestStart: 4),
                       resumed: Bool = true) -> AgentChatE2EVerdict.QuestionObservation {
    AgentChatE2EVerdict.QuestionObservation(expectedAnswers: [firstAnswers, secondAnswers], threadAtKill: threadAtKill,
                                            firstSendAfterResume: firstSend, resumedFromPendingAsk: resumed)
}

private func askObservation(persisted: AgentThread? = askPersisted(),
                            question: AgentChatE2EVerdict.QuestionObservation = questions()) -> AgentChatE2EVerdict.Observation {
    observation(persisted: persisted, question: question)
}

@Suite struct AgentChatE2EVerdictQuestionTests {
    @Test func askKillResumeUndoPasses() {
        let v = AgentChatE2EVerdict.evaluate(askObservation())
        #expect(v.reasons.isEmpty)
        #expect(v.pass)
    }

    @Test func aRunWithoutQuestionsStillPasses() {
        #expect(AgentChatE2EVerdict.evaluate(observation()).pass)
    }

    @Test func failsIfAnAskHasNoToolResultWithTheEncodedAnswers() {
        let wrong = askPersisted(answersForSecond: [AgentAnswer(questionID: "q1", choice: "Dark"), AgentAnswer(questionID: "q2", youDecide: true)])
        let v = AgentChatE2EVerdict.evaluate(askObservation(persisted: wrong))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("ask 2") && $0.contains("answers") })
    }

    @Test func failsIfFewerAsksWereMadeThanScripted() {
        var thread = askPersisted()
        thread.messages = Array(thread.messages.prefix(4)) + [AgentMessage(role: .user, content: [.text(AgentChat.undoNote)])]
        let v = AgentChatE2EVerdict.evaluate(askObservation(persisted: thread))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("asks") })
    }

    @Test func failsIfRequestTwoGotASecondSummaryOrTheIndexMoved() {
        let doubled = askPersisted(requests: [askSummary(0, turns: 1...3), askSummary(1, turns: 1...2, first: 4),
                                              askSummary(2, turns: 3...4, first: 4)])
        #expect(AgentChatE2EVerdict.evaluate(askObservation(persisted: doubled)).reasons.contains { $0.contains("requests") })
        let skipped = askPersisted(requests: [askSummary(0, turns: 1...3), askSummary(2, turns: 1...4, first: 4)])
        #expect(!AgentChatE2EVerdict.evaluate(askObservation(persisted: skipped)).pass)
    }

    @Test func failsIfTheTurnCountRestartedAfterTheKill() {
        let restarted = askPersisted(requests: [askSummary(0, turns: 1...3), AgentRequestSummary(
            index: 1, prompt: "p1", firstMessageIndex: 4, outcome: "succeeded", outcomeDetail: nil, usage: TokenUsage(), costUSD: nil,
            filesChanged: [], log: turnLog(1...1) + turnLog(1...3), startedAt: Date(timeIntervalSince1970: 0), wallTimeSeconds: 0,
            questions: [QuestionRound(asked: 2, answered: 2)])])
        let v = AgentChatE2EVerdict.evaluate(askObservation(persisted: restarted))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("turn") })
    }

    @Test func failsIfASummaryRecordsNoQuestions() {
        let missing = askPersisted(requests: [askSummary(0, turns: 1...3), askSummary(1, turns: 1...4, questions: nil, first: 4)])
        let v = AgentChatE2EVerdict.evaluate(askObservation(persisted: missing))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("questions") })
    }

    @Test func failsIfTheCountedAnswersDontMatchWhatWasAnswered() {
        let miscounted = askPersisted(requests: [askSummary(0, turns: 1...3, questions: [QuestionRound(asked: 2, answered: 2)]),
                                                 askSummary(1, turns: 1...4, questions: [QuestionRound(asked: 2, answered: 2)], first: 4)])
        let v = AgentChatE2EVerdict.evaluate(askObservation(persisted: miscounted))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("questions") })
    }

    @Test func failsIfTheKilledThreadWasNotPausedOnTheAsk() {
        #expect(AgentChatE2EVerdict.evaluate(askObservation(question: questions(threadAtKill: killedThread(paused: false)))).reasons
            .contains { $0.contains("paused") })
        #expect(AgentChatE2EVerdict.evaluate(askObservation(question: questions(threadAtKill: nil))).reasons
            .contains { $0.contains("paused") })
    }

    @Test func failsIfTheResumedRunDidNotStartFromTheSavedThreadPlusTheAnswer() {
        let altered = [AgentMessage(role: .user, content: [.text("different")])] + killedMessages.dropFirst() + [answerMessage("a2", secondAnswers)]
        #expect(AgentChatE2EVerdict.evaluate(askObservation(question: questions(firstSend: altered))).reasons.contains { $0.contains("saved thread") })
        #expect(AgentChatE2EVerdict.evaluate(askObservation(question: questions(firstSend: killedMessages))).reasons.contains { $0.contains("saved thread") })
        let wrongAnswer = killedMessages + [answerMessage("a2", firstAnswers)]
        #expect(AgentChatE2EVerdict.evaluate(askObservation(question: questions(firstSend: wrongAnswer))).reasons.contains { $0.contains("saved thread") })
        #expect(AgentChatE2EVerdict.evaluate(askObservation(question: questions(firstSend: nil))).reasons.contains { $0.contains("saved thread") })
    }

    @Test func failsIfTheRelaunchDidNotFindThePendingAsk() {
        #expect(AgentChatE2EVerdict.evaluate(askObservation(question: questions(resumed: false))).reasons.contains { $0.contains("pending ask") })
    }

    @Test func failsIfRequestTwoCameBackWithADifferentMessageOffset() {
        let moved = askPersisted(requests: [askSummary(0, turns: 1...3), askSummary(1, turns: 1...4, questions: [QuestionRound(asked: 2, answered: 2)], first: 2)])
        #expect(AgentChatE2EVerdict.evaluate(askObservation(persisted: moved)).reasons.contains { $0.contains("first message") })
    }
}



// MARK: Runs (agent run tool, final check, crash capture)

private func crashedRunResult() -> String {
    "The app crashed after 0.3 s: SIGTRAP. Fatal error: Unexpectedly found nil\nOutput:\nbooting"
}

private func runThread(request1: [AgentAppRunSummary]? = [.init(outcome: .crashed, ranForMs: 300, isFinal: false),
                                                           .init(outcome: .running, ranForMs: 5_000, isFinal: true)],
                       request2: [AgentAppRunSummary]? = [.init(outcome: .running, ranForMs: 5_000, isFinal: true)],
                       result: String? = crashedRunResult()) -> AgentThread {
    var t = thread()
    t.requests[0].runs = request1
    t.requests[1].runs = request2
    if let result {
        t.messages.insert(AgentMessage(role: .user, content: [.toolResult(toolUseID: "r1", text: result, isError: false)]), at: 1)
    }
    return t
}

private let goodRuns = AgentChatE2EVerdict.RunObservation(
    crashRunHasOutputFile: true, crashRecordedInResult: "SIGTRAP: Fatal error: Unexpectedly found nil",
    appOpenAfterRequest: [true, true])

private func runsObservation(runs: AgentChatE2EVerdict.RunObservation? = goodRuns,
                             thread: AgentThread? = runThread()) -> AgentChatE2EVerdict.Observation {
    observation(persisted: thread, runs: runs)
}

@Suite struct AgentChatE2EVerdictRunTests {
    @Test func theExpectedRunsPass() {
        let v = AgentChatE2EVerdict.evaluate(runsObservation())
        #expect(v.reasons.isEmpty)
    }

    @Test func runChecksAreSkippedWithoutARunObservation() {
        #expect(AgentChatE2EVerdict.evaluate(observation()).pass)
    }

    @Test func failsIfRequestOneDidNotRecordACrashThenAFinalCheck() {
        for runs in [nil, [], [AgentAppRunSummary(outcome: .running, ranForMs: 5_000, isFinal: true)],
                     [AgentAppRunSummary(outcome: .crashed, ranForMs: 300, isFinal: false),
                      AgentAppRunSummary(outcome: .crashed, ranForMs: 300, isFinal: true)]] as [[AgentAppRunSummary]?] {
            let v = AgentChatE2EVerdict.evaluate(runsObservation(thread: runThread(request1: runs)))
            #expect(!v.pass)
            #expect(v.reasons.contains { $0.contains("request 1") && $0.contains("runs") })
        }
    }

    @Test func failsIfRequestTwoWasNotJustAHealthyFinalCheck() {
        let v = AgentChatE2EVerdict.evaluate(runsObservation(thread: runThread(request2: nil)))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("request 2") && $0.contains("runs") })
    }

    @Test(arguments: ["The app is running.", "The app crashed: SIGTRAP. Fatal error: nil\nOutput:\n", "The app crashed.\nbooting"])
    func failsIfTheCrashedRunResultLacksTheCrashTheReasonOrTheOutput(text: String) {
        let v = AgentChatE2EVerdict.evaluate(runsObservation(thread: runThread(result: text)))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("run tool_result") })
    }

    @Test func failsIfNoRunResultReachedTheModel() {
        let v = AgentChatE2EVerdict.evaluate(runsObservation(thread: runThread(result: nil)))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("run tool_result") })
    }

    @Test func failsIfTheCrashRunFolderHasNoOutputFile() {
        let runs = AgentChatE2EVerdict.RunObservation(crashRunHasOutputFile: false, crashRecordedInResult: goodRuns.crashRecordedInResult,
                                                      appOpenAfterRequest: [true, true])
        let v = AgentChatE2EVerdict.evaluate(runsObservation(runs: runs))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("guest-output.txt") })
    }

    @Test(arguments: [nil, "", "exit 1"] as [String?])
    func failsIfResultJSONHoldsNoCrashReason(reason: String?) {
        let runs = AgentChatE2EVerdict.RunObservation(crashRunHasOutputFile: true, crashRecordedInResult: reason,
                                                      appOpenAfterRequest: [true, true])
        let v = AgentChatE2EVerdict.evaluate(runsObservation(runs: runs))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("result.json") })
    }

    @Test(arguments: [[true, false], [false, true], [true]] as [[Bool]])
    func failsUnlessTheAppWasOpenAfterEveryRequest(open: [Bool]) {
        let runs = AgentChatE2EVerdict.RunObservation(crashRunHasOutputFile: true, crashRecordedInResult: goodRuns.crashRecordedInResult,
                                                      appOpenAfterRequest: open)
        let v = AgentChatE2EVerdict.evaluate(runsObservation(runs: runs))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("open") })
    }
}
