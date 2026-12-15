import Testing
import Foundation
@testable import EditRunKit

private let theme = AgentQuestion(id: "q1", question: "Theme?", options: ["Light", "Dark"], allowText: false)
private let name = AgentQuestion(id: "q2", question: "Name?", options: [], allowText: true)
private let extras = AgentQuestion(id: "q3", question: "Extras?", options: ["None", "Streaks"], allowText: true)

@Suite struct AgentAnswerDraftTests {
    @Test func continueIsDisabledUntilEveryCardHasAnAnswer() {
        var draft = AgentAnswerDraft(questions: [theme, name])
        #expect(!draft.canContinue)
        draft.select(option: "Dark", for: "q1")
        #expect(!draft.canContinue)
        draft.setText("Tally", for: "q2")
        #expect(draft.canContinue)
    }

    @Test func youDecideCountsAsAnAnswer() {
        var draft = AgentAnswerDraft(questions: [theme, name])
        draft.setYouDecide(true, for: "q1")
        draft.setYouDecide(true, for: "q2")
        #expect(draft.canContinue)
        #expect(draft.answers == [AgentAnswer(questionID: "q1", youDecide: true), AgentAnswer(questionID: "q2", youDecide: true)])
    }

    @Test func whitespaceOnlyTextIsNotAnAnswer() {
        var draft = AgentAnswerDraft(questions: [name])
        draft.setText("  \n ", for: "q2")
        #expect(!draft.canContinue)
    }

    @Test func typingKeepsTheChosenChipAndBothAreEncoded() {
        var draft = AgentAnswerDraft(questions: [extras])
        draft.select(option: "Streaks", for: "q3")
        draft.setText("  and reminders ", for: "q3")
        #expect(draft.answers == [AgentAnswer(questionID: "q3", choice: "Streaks", text: "and reminders")])
    }

    @Test func tappingTheChosenChipAgainClearsIt() {
        var draft = AgentAnswerDraft(questions: [theme])
        draft.select(option: "Dark", for: "q1")
        draft.select(option: "Dark", for: "q1")
        #expect(draft.choice(for: "q1") == nil && !draft.canContinue)
        draft.select(option: "Dark", for: "q1")
        draft.select(option: "Light", for: "q1")
        #expect(draft.choice(for: "q1") == "Light")
    }

    @Test func youDecideAndAnAnswerReplaceEachOther() {
        var draft = AgentAnswerDraft(questions: [extras])
        draft.select(option: "None", for: "q3")
        draft.setText("x", for: "q3")
        draft.setYouDecide(true, for: "q3")
        #expect(draft.choice(for: "q3") == nil && draft.text(for: "q3").isEmpty && draft.isYouDecide("q3"))
        draft.select(option: "None", for: "q3")
        #expect(!draft.isYouDecide("q3") && draft.choice(for: "q3") == "None")
        draft.setYouDecide(true, for: "q3")
        draft.setText("typed", for: "q3")
        #expect(!draft.isYouDecide("q3"))
        draft.setYouDecide(false, for: "q3")
        #expect(draft.text(for: "q3") == "typed")
    }

    @Test func textForAQuestionThatDoesNotAllowItAndUnknownOptionsAreIgnored() {
        var draft = AgentAnswerDraft(questions: [theme])
        draft.setText("hello", for: "q1")
        draft.select(option: "Purple", for: "q1")
        draft.select(option: "Dark", for: "nope")
        #expect(!draft.canContinue)
        #expect(draft.text(for: "q1").isEmpty && draft.choice(for: "q1") == nil)
    }

    @Test func aCompleteDraftProducesAnswersTheRunnerAccepts() {
        var draft = AgentAnswerDraft(questions: [theme, name, extras])
        draft.select(option: "Light", for: "q1")
        draft.setText("Tally", for: "q2")
        draft.setYouDecide(true, for: "q3")
        #expect(draft.canContinue)
        #expect(AskUser.problem(in: draft.answers, for: [theme, name, extras]) == nil)
    }
}

private func ask(_ id: String, _ questions: [AgentQuestion]) -> ContentBlock {
    let items = questions.map { q in
        #"{"id":"\#(q.id)","question":"\#(q.question)","options":\#(JSONValue.array(q.options.map { .string($0) }).serialized()),"allow_text":\#(q.allowText)}"#
    }
    let json = #"{"questions":[\#(items.joined(separator: ","))]}"#
    return .toolUse(id: id, name: "ask_user", input: try? JSONValue.parse(json), rawInput: json)
}
private func user(_ blocks: ContentBlock...) -> AgentMessage { AgentMessage(role: .user, content: blocks) }
private func assistant(_ blocks: ContentBlock...) -> AgentMessage { AgentMessage(role: .assistant, content: blocks) }
private func answered(_ id: String, _ questions: [AgentQuestion], _ answers: [AgentAnswer]) -> ContentBlock {
    .toolResult(toolUseID: id, text: AskUser.result(for: questions, answers: answers), isError: false)
}
private func summary(_ index: Int, firstMessageIndex: Int) -> AgentRequestSummary {
    AgentRequestSummary(index: index, prompt: "p\(index)", firstMessageIndex: firstMessageIndex, outcome: "succeeded",
                        outcomeDetail: nil, usage: TokenUsage(), costUSD: nil, filesChanged: [], log: [],
                        startedAt: Date(timeIntervalSince1970: 0), wallTimeSeconds: 0)
}

@Suite struct AgentQuestionHistoryTests {
    @Test func eachAskRoundOfARequestListsQuestionsWithTheirAnswers() {
        let first = [theme, name]
        let second = [extras]
        let thread = AgentThread(model: "m", messages: [
            user(.text("go")),
            assistant(ask("a1", first)),
            user(answered("a1", first, [AgentAnswer(questionID: "q1", choice: "Dark"), AgentAnswer(questionID: "q2", youDecide: true)])),
            assistant(ask("a2", second)),
            user(answered("a2", second, [AgentAnswer(questionID: "q3", choice: "Streaks", text: "and reminders")])),
            assistant(.text("Done.")),
        ], requests: [summary(0, firstMessageIndex: 0)])

        let rounds = AgentQuestionHistory.rounds(in: thread, request: 0)
        #expect(rounds == [
            [AgentQuestionExchange(question: "Theme?", answer: "Dark"), AgentQuestionExchange(question: "Name?", answer: "You decide")],
            [AgentQuestionExchange(question: "Extras?", answer: "Streaks · and reminders")],
        ])
    }

    @Test func aTypedAnswerShowsItsText() {
        let thread = AgentThread(model: "m", messages: [
            user(.text("go")), assistant(ask("a1", [name])),
            user(answered("a1", [name], [AgentAnswer(questionID: "q2", text: "Tally")])), assistant(.text("ok")),
        ], requests: [summary(0, firstMessageIndex: 0)])
        #expect(AgentQuestionHistory.rounds(in: thread, request: 0) == [[AgentQuestionExchange(question: "Name?", answer: "Tally")]])
    }

    @Test func aCancelledAskReadsNotAnswered() {
        let thread = AgentThread(model: "m", messages: [
            user(.text("go")), assistant(ask("a1", [theme, name])),
            user(.toolResult(toolUseID: "a1", text: AgentRunner.notRun, isError: true)),
        ], requests: [summary(0, firstMessageIndex: 0)])
        #expect(AgentQuestionHistory.rounds(in: thread, request: 0) == [[
            AgentQuestionExchange(question: "Theme?", answer: "Not answered"),
            AgentQuestionExchange(question: "Name?", answer: "Not answered"),
        ]])
    }

    @Test func aRequestOnlyShowsTheAsksMadeInItsOwnMessages() {
        let thread = AgentThread(model: "m", messages: [
            user(.text("one")), assistant(ask("a1", [theme])),
            user(answered("a1", [theme], [AgentAnswer(questionID: "q1", choice: "Light")])), assistant(.text("Done.")),
            user(.text("two")), assistant(.text("Done.")),
        ], requests: [summary(0, firstMessageIndex: 0), summary(1, firstMessageIndex: 4)])
        #expect(AgentQuestionHistory.rounds(in: thread, request: 0).count == 1)
        #expect(AgentQuestionHistory.rounds(in: thread, request: 1).isEmpty)
    }

    @Test func anAskStillWaitingForAnAnswerIsNotInTheHistoryYet() {
        let thread = AgentThread(model: "m", messages: [user(.text("go")), assistant(ask("a1", [theme]))],
                                 requests: [], pendingRequest: nil)
        #expect(AgentQuestionHistory.rounds(in: thread, request: 0).isEmpty)
    }

    @Test func theLastFinishedRequestStopsWhereAPausedRequestBegins() {
        let pending = AgentPendingRequest(index: 1, prompt: "two", firstMessageIndex: 4, startedAt: Date(timeIntervalSince1970: 0),
                                          progress: .init())
        let thread = AgentThread(model: "m", messages: [
            user(.text("one")), assistant(.text("Done.")),
            user(.text("filler")), assistant(.text("Done.")),
            user(.text("two")), assistant(ask("a1", [theme])),
            user(answered("a1", [theme], [AgentAnswer(questionID: "q1", choice: "Light")])),
            assistant(ask("a2", [name])),
        ], requests: [summary(0, firstMessageIndex: 0)], pendingRequest: pending)
        #expect(AgentQuestionHistory.rounds(in: thread, request: 0).isEmpty)
    }

    @Test func aRequestIndexThatDoesNotExistHasNoRounds() {
        let thread = AgentThread(model: "m", messages: [user(.text("go"))])
        #expect(AgentQuestionHistory.rounds(in: thread, request: 3).isEmpty)
    }
}
