import Testing
import Foundation
@testable import EditRunKit

private func input(_ text: String) -> JSONValue { try! JSONValue.parse(text) }

private func questions(_ result: Result<[AgentQuestion], ToolInputError>) -> [AgentQuestion]? {
    if case .success(let q) = result { q } else { nil }
}

private func message(_ result: Result<[AgentQuestion], ToolInputError>) -> String? {
    if case .failure(let e) = result { e.message } else { nil }
}

private func askJSON(_ items: [String]) -> JSONValue {
    input(#"{"questions":[\#(items.joined(separator: ","))]}"#)
}

private func item(id: String = "q1", question: String = "Which theme?", options: String = #"["Light","Dark"]"#,
                  allowText: String = "false") -> String {
    #"{"id":"\#(id)","question":"\#(question)","options":\#(options),"allow_text":\#(allowText)}"#
}

@Suite struct AgentQuestionsTests {
    @Test func validInputDecodesInOrder() throws {
        let parsed = try #require(questions(AskUser.validate(askJSON([
            item(id: "a"), item(id: "b", question: "Name?", options: "[]", allowText: "true"),
        ]))))
        #expect(parsed == [
            AgentQuestion(id: "a", question: "Which theme?", options: ["Light", "Dark"], allowText: false),
            AgentQuestion(id: "b", question: "Name?", options: [], allowText: true),
        ])
    }

    @Test func aQuestionWithoutOptionsAlwaysAllowsText() throws {
        let parsed = try #require(questions(AskUser.validate(askJSON([item(options: "[]", allowText: "false")]))))
        #expect(parsed[0].allowText)
    }

    @Test func optionsAndAllowTextAreOptional() throws {
        let parsed = try #require(questions(AskUser.validate(askJSON([#"{"id":"a","question":"Why?"}"#]))))
        #expect(parsed == [AgentQuestion(id: "a", question: "Why?", options: [], allowText: true)])
    }

    @Test func zeroOrFiveQuestionsAreRejected() {
        #expect(message(AskUser.validate(askJSON([])))?.contains("1 to 4") == true)
        let five = (1...5).map { item(id: "q\($0)") }
        #expect(message(AskUser.validate(askJSON(five)))?.contains("1 to 4") == true)
        #expect(questions(AskUser.validate(askJSON((1...4).map { item(id: "q\($0)") }))) != nil)
    }

    @Test func sixOptionsAreRejectedAndFiveAreFine() {
        let six = #"["a","b","c","d","e","f"]"#
        #expect(message(AskUser.validate(askJSON([item(options: six)])))?.contains("5 options") == true)
        #expect(questions(AskUser.validate(askJSON([item(options: #"["a","b","c","d","e"]"#)]))) != nil)
    }

    @Test func emptyQuestionOrOptionIsRejected() {
        #expect(message(AskUser.validate(askJSON([item(question: "  ")]))) != nil)
        #expect(message(AskUser.validate(askJSON([item(options: #"["ok",""]"#)]))) != nil)
        #expect(message(AskUser.validate(askJSON([item(id: "")]))) != nil)
    }

    @Test func duplicateOptionsWithinAQuestionAreRejectedButTheSameOptionAcrossQuestionsIsFine() {
        let twice = message(AskUser.validate(askJSON([item(options: #"["Dark","Light","Dark"]"#)])))
        #expect(twice?.contains("Dark") == true && twice?.contains("Question 1") == true)
        #expect(questions(AskUser.validate(askJSON([item(id: "a", options: #"["Dark"]"#), item(id: "b", options: #"["Dark"]"#)]))) != nil)
    }

    @Test func duplicateIDsAreRejected() {
        #expect(message(AskUser.validate(askJSON([item(id: "x"), item(id: "x")])))?.contains("x") == true)
    }

    @Test(arguments: [
        #"{"questions":"nope"}"#,
        #"{"questions":["nope"]}"#,
        #"{"questions":[{"id":3,"question":"q"}]}"#,
        #"{"questions":[{"id":"a","question":"q","options":"x"}]}"#,
        #"{"questions":[{"id":"a","question":"q","options":[1]}]}"#,
        #"{"questions":[{"id":"a","question":"q","allow_text":"yes"}]}"#,
        #"{"questions":[{"id":"a","question":"q","extra":1}]}"#,
        #"{"questions":[{"id":"a"}]}"#,
        #"{"questions":[{"id":"a","question":"q"}],"extra":1}"#,
        #"{}"#,
        #"[]"#,
    ])
    func malformedInputIsRejected(json: String) {
        #expect(message(AskUser.validate(input(json))) != nil)
    }

    @Test func missingInputSaysItWasTruncated() {
        #expect(message(AskUser.validate(nil))?.contains("truncated") == true)
    }

    // MARK: Result encoding

    private let asked = [
        AgentQuestion(id: "q1", question: "Theme?", options: ["Light", "Dark"], allowText: false),
        AgentQuestion(id: "q2", question: "Name?", options: [], allowText: true),
        AgentQuestion(id: "q3", question: "Extras?", options: ["None"], allowText: true),
    ]

    @Test func youDecideIsEncodedAsSkipped() {
        let text = AskUser.result(for: asked, answers: [
            AgentAnswer(questionID: "q1", choice: "Dark"),
            AgentAnswer(questionID: "q2", text: "Tally"),
            AgentAnswer(questionID: "q3", youDecide: true),
        ])
        #expect(text.contains(#""skipped":"user said \"you decide\"""#))
        #expect(text.contains(#""choice":"Dark""#))
        #expect(text.contains(#""text":"Tally""#))
    }

    @Test func resultRoundTripsThroughParse() throws {
        let text = AskUser.result(for: asked, answers: [
            AgentAnswer(questionID: "q1", choice: "Dark", text: "but not too dark"),
            AgentAnswer(questionID: "q2", text: "Quote \" and \n newline"),
            AgentAnswer(questionID: "q3", youDecide: true),
        ])
        let parsed = try #require(AskUser.parseResult(text))
        #expect(parsed == [
            AgentAnsweredQuestion(id: "q1", question: "Theme?", choice: "Dark", text: "but not too dark", youDecide: false),
            AgentAnsweredQuestion(id: "q2", question: "Name?", choice: nil, text: "Quote \" and \n newline", youDecide: false),
            AgentAnsweredQuestion(id: "q3", question: "Extras?", choice: nil, text: nil, youDecide: true),
        ])
    }

    @Test func parseRejectsTextThatIsNotAnAnswerResult() {
        #expect(AskUser.parseResult("Not run: the request stopped.") == nil)
        #expect(AskUser.parseResult(#"{"other":1}"#) == nil)
        #expect(AskUser.parseResult(#"{"answers":[{"id":"a"}]}"#) == nil)
    }
}

@Suite struct AgentAnswerCheckTests {
    private let asked = [
        AgentQuestion(id: "q1", question: "Theme?", options: ["Light", "Dark"], allowText: false),
        AgentQuestion(id: "q2", question: "Name?", options: [], allowText: true),
    ]

    @Test func completeAnswersPass() {
        let answers = [AgentAnswer(questionID: "q2", text: "Tally"), AgentAnswer(questionID: "q1", choice: "Dark")]
        #expect(AskUser.problem(in: answers, for: asked) == nil)
        #expect(AskUser.problem(in: [AgentAnswer(questionID: "q1", youDecide: true),
                                     AgentAnswer(questionID: "q2", youDecide: true)], for: asked) == nil)
    }

    @Test func missingDuplicateOrUnknownAnswersAreProblems() {
        #expect(AskUser.problem(in: [AgentAnswer(questionID: "q1", choice: "Dark")], for: asked) != nil)
        let twice = [AgentAnswer(questionID: "q1", choice: "Dark"), AgentAnswer(questionID: "q1", choice: "Light"),
                     AgentAnswer(questionID: "q2", text: "x")]
        #expect(AskUser.problem(in: twice, for: asked) != nil)
        let unknown = [AgentAnswer(questionID: "q1", choice: "Dark"), AgentAnswer(questionID: "q2", text: "x"),
                       AgentAnswer(questionID: "q9", text: "x")]
        #expect(AskUser.problem(in: unknown, for: asked) != nil)
    }

    @Test func aChoiceOutsideTheOptionsOrEmptyTextIsAProblem() {
        let badChoice = [AgentAnswer(questionID: "q1", choice: "Purple"), AgentAnswer(questionID: "q2", text: "x")]
        #expect(AskUser.problem(in: badChoice, for: asked) != nil)
        let blankText = [AgentAnswer(questionID: "q1", choice: "Dark"), AgentAnswer(questionID: "q2", text: "  ")]
        #expect(AskUser.problem(in: blankText, for: asked) != nil)
        let empty = [AgentAnswer(questionID: "q1", choice: "Dark"), AgentAnswer(questionID: "q2")]
        #expect(AskUser.problem(in: empty, for: asked) != nil)
    }
}
