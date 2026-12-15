import Foundation

/// One clarifying question the agent asks the user.
public struct AgentQuestion: Equatable, Sendable {
    public let id: String
    public let question: String
    public let options: [String]
    public let allowText: Bool
    public init(id: String, question: String, options: [String], allowText: Bool) {
        self.id = id; self.question = question; self.options = options; self.allowText = allowText
    }
}

/// The questions of one `ask_user` call, tied to the `tool_use` they answer. A `request_network_access` call is a
/// batch of one Allow / Don't Allow question with `approval` set, so it waits, parks and resumes exactly like questions.
public struct AgentQuestionBatch: Equatable, Sendable {
    public let toolUseID: String
    public let questions: [AgentQuestion]
    /// Set when the batch asks to approve a network domain; the UI shows an approval card instead of questions.
    public let approval: NetworkApproval?
    public init(toolUseID: String, questions: [AgentQuestion], approval: NetworkApproval? = nil) {
        self.toolUseID = toolUseID; self.questions = questions; self.approval = approval
    }
}

/// The user's answer to one question: a chosen option, free text (both may be present), or "you decide".
public struct AgentAnswer: Equatable, Sendable {
    public let questionID: String
    public let choice: String?
    public let text: String?
    public let youDecide: Bool
    public init(questionID: String, choice: String? = nil, text: String? = nil, youDecide: Bool = false) {
        self.questionID = questionID; self.choice = choice; self.text = text; self.youDecide = youDecide
    }
}

/// A question paired with its answer, as parsed back out of an `ask_user` tool result.
public struct AgentAnsweredQuestion: Equatable, Sendable {
    public let id: String
    public let question: String
    public let choice: String?
    public let text: String?
    public let youDecide: Bool
    public init(id: String, question: String, choice: String?, text: String?, youDecide: Bool) {
        self.id = id; self.question = question; self.choice = choice; self.text = text; self.youDecide = youDecide
    }
}

/// The `ask_user` tool: its schema, input validation and result encoding. It has its own validator because the
/// shared tool table only models flat string parameters.
public enum AskUser {
    public static let name = "ask_user"
    public static let maxQuestions = 4
    public static let maxOptions = 5
    static let skippedText = #"user said "you decide""#

    public static let spec = ToolSpec(
        name: name,
        description: "Ask the user 1 to 4 short clarifying questions and wait for their answers, which come back as "
            + "the tool result. Call it on its own, never together with other tools. Offer concrete options where you can.",
        inputSchema: .object([
            "type": .string("object"),
            "properties": .object([
                "questions": .object([
                    "type": .string("array"),
                    // No minItems/maxItems: the API rejects them on tool schemas. `validate` enforces the counts.
                    "description": .string("The questions, answered together: 1–4 questions."),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "id": .object(["type": .string("string"), "description": .string("A short unique id, such as q1.")]),
                            "question": .object(["type": .string("string"), "description": .string("The question text.")]),
                            "options": .object([
                                "type": .string("array"),
                                "items": .object(["type": .string("string")]),
                                "description": .string("Suggested answers: 0–5 options, each unique; may be empty."),
                            ]),
                            "allow_text": .object([
                                "type": .string("boolean"),
                                "description": .string("Whether the user may also type an answer. Always true when there are no options."),
                            ]),
                        ]),
                        "required": .array([.string("id"), .string("question")]),
                        "additionalProperties": .bool(false),
                    ]),
                ]),
            ]),
            "required": .array([.string("questions")]),
            "additionalProperties": .bool(false),
        ]))

    // MARK: Validation

    public static func validate(_ input: JSONValue?) -> Result<[AgentQuestion], ToolInputError> {
        guard let input else {
            return .failure(ToolInputError("The input for ask_user was truncated or was not valid JSON."))
        }
        guard case .object(let members) = input else {
            return .failure(ToolInputError("The input for ask_user must be a JSON object."))
        }
        if let extra = members.first(where: { $0.key != "questions" }) {
            return .failure(ToolInputError("Unexpected key \"\(extra.key)\" for ask_user. Allowed keys: questions."))
        }
        guard case .array(let items)? = input["questions"] else {
            return .failure(ToolInputError("Missing required key \"questions\" for ask_user, which must be an array."))
        }
        guard (1...maxQuestions).contains(items.count) else {
            return .failure(ToolInputError("ask_user takes 1 to \(maxQuestions) questions, but got \(items.count)."))
        }
        var questions: [AgentQuestion] = []
        for (index, item) in items.enumerated() {
            switch question(from: item, at: index) {
            case .success(let q): questions.append(q)
            case .failure(let error): return .failure(error)
            }
        }
        var seen = Set<String>()
        if let duplicate = questions.first(where: { !seen.insert($0.id).inserted }) {
            return .failure(ToolInputError("Question ids must be unique, but \"\(duplicate.id)\" appears twice."))
        }
        return .success(questions)
    }

    private static let questionKeys: Set<String> = ["id", "question", "options", "allow_text"]

    private static func question(from item: JSONValue, at index: Int) -> Result<AgentQuestion, ToolInputError> {
        let label = "Question \(index + 1)"
        func fail(_ message: String) -> Result<AgentQuestion, ToolInputError> {
            .failure(ToolInputError("\(label): \(message)"))
        }
        guard case .object(let members) = item else { return fail("must be an object.") }
        if let extra = members.first(where: { !questionKeys.contains($0.key) }) {
            return fail("unexpected key \"\(extra.key)\". Allowed keys: id, question, options, allow_text.")
        }
        guard let id = item["id"]?.stringValue, !id.isEmpty else { return fail("\"id\" must be a non-empty string.") }
        guard let text = item["question"]?.stringValue,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return fail("\"question\" must be a non-empty string.")
        }
        var options: [String] = []
        if let raw = item["options"] {
            guard case .array(let values) = raw else { return fail("\"options\" must be an array of strings.") }
            guard values.count <= maxOptions else { return fail("at most \(maxOptions) options, but got \(values.count).") }
            for value in values {
                guard let option = value.stringValue,
                      !option.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return fail("every option must be a non-empty string.")
                }
                guard !options.contains(option) else { return fail("the option \"\(option)\" appears twice.") }
                options.append(option)
            }
        }
        var allowText = false
        if let raw = item["allow_text"] {
            guard case .bool(let flag) = raw else { return fail("\"allow_text\" must be true or false.") }
            allowText = flag
        }
        return .success(AgentQuestion(id: id, question: text, options: options, allowText: allowText || options.isEmpty))
    }

    // MARK: Result

    /// The tool result text, in question order. A question with no matching answer reads as "you decide".
    public static func result(for questions: [AgentQuestion], answers: [AgentAnswer]) -> String {
        let entries = questions.map { question -> JSONValue in
            let answer = answers.first { $0.questionID == question.id }
            var members: [JSONValue.Member] = [.init(key: "id", value: .string(question.id)),
                                               .init(key: "question", value: .string(question.question))]
            if let answer, !answer.youDecide {
                if let choice = answer.choice { members.append(.init(key: "choice", value: .string(choice))) }
                if let text = answer.text { members.append(.init(key: "text", value: .string(text))) }
            } else {
                members.append(.init(key: "skipped", value: .string(skippedText)))
            }
            return .object(members)
        }
        return JSONValue.object(["answers": .array(entries)]).serialized()
    }

    /// Reads a result written by `result(for:answers:)`; nil for anything else (an error or "Not run" result).
    public static func parseResult(_ text: String) -> [AgentAnsweredQuestion]? {
        guard let root = try? JSONValue.parse(Data(text.utf8)), case .array(let entries)? = root["answers"] else { return nil }
        var parsed: [AgentAnsweredQuestion] = []
        for entry in entries {
            guard let id = entry["id"]?.stringValue, let question = entry["question"]?.stringValue else { return nil }
            parsed.append(AgentAnsweredQuestion(
                id: id, question: question, choice: entry["choice"]?.stringValue, text: entry["text"]?.stringValue,
                youDecide: entry["skipped"] != nil))
        }
        return parsed
    }
}

/// How many questions one ask round carried and how many the user really answered (the rest were "you decide").
public struct QuestionRound: Codable, Equatable, Sendable {
    public var asked: Int
    public var answered: Int
    public init(asked: Int, answered: Int) { self.asked = asked; self.answered = answered }
}

extension AskUser {
    /// Why `answers` can't answer `questions`, or nil if they can. A violation is a bug in the answering UI.
    public static func problem(in answers: [AgentAnswer], for questions: [AgentQuestion]) -> String? {
        var seen = Set<String>()
        for answer in answers {
            guard let question = questions.first(where: { $0.id == answer.questionID }) else {
                return "answer for unknown question \"\(answer.questionID)\""
            }
            guard seen.insert(answer.questionID).inserted else { return "question \"\(question.id)\" answered twice" }
            if let choice = answer.choice, !question.options.contains(choice) {
                return "\"\(choice)\" is not an option of question \"\(question.id)\""
            }
            if let text = answer.text, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "empty text for question \"\(question.id)\""
            }
            if !answer.youDecide, answer.choice == nil, answer.text == nil {
                return "question \"\(question.id)\" has no answer"
            }
        }
        if let missing = questions.first(where: { !seen.contains($0.id) }) {
            return "question \"\(missing.id)\" was not answered"
        }
        return nil
    }
}
