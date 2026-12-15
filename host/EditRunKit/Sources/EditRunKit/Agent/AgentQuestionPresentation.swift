import Foundation

/// The state of the question cards while the user answers: a chosen option and/or typed text per question, or
/// "You decide". Choosing or typing replaces "You decide", and choosing "You decide" clears the rest, so what a
/// card shows is always what `answers` sends.
public struct AgentAnswerDraft: Equatable, Sendable {
    private struct Entry: Equatable, Sendable {
        var choice: String?
        var text = ""
        var youDecide = false

        var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var isAnswered: Bool { youDecide || choice != nil || !trimmedText.isEmpty }
    }

    public let questions: [AgentQuestion]
    private var entries: [String: Entry] = [:]

    public init(questions: [AgentQuestion]) { self.questions = questions }

    public func choice(for id: String) -> String? { entries[id]?.choice }
    public func text(for id: String) -> String { entries[id]?.text ?? "" }
    public func isYouDecide(_ id: String) -> Bool { entries[id]?.youDecide ?? false }

    /// Chooses an option; choosing the chosen one again clears it. Options the question doesn't offer are ignored.
    public mutating func select(option: String, for id: String) {
        guard let question = question(id), question.options.contains(option) else { return }
        var entry = entries[id] ?? Entry()
        entry.choice = entry.choice == option ? nil : option
        entry.youDecide = false
        entries[id] = entry
    }

    /// Sets the typed text. Ignored for a question that doesn't take text; any chosen option stays.
    public mutating func setText(_ text: String, for id: String) {
        guard question(id)?.allowText == true else { return }
        var entry = entries[id] ?? Entry()
        entry.text = text
        if !entry.trimmedText.isEmpty { entry.youDecide = false }
        entries[id] = entry
    }

    /// "You decide" on clears the option and text; off leaves the card as it is.
    public mutating func setYouDecide(_ on: Bool, for id: String) {
        guard question(id) != nil else { return }
        var entry = entries[id] ?? Entry()
        if on { entry = Entry(youDecide: true) } else { entry.youDecide = false }
        entries[id] = entry
    }

    /// Every card has an option, some text, or "You decide".
    public var canContinue: Bool { questions.allSatisfy { entries[$0.id]?.isAnswered == true } }

    /// The answers in question order, leaving out cards that aren't answered yet.
    public var answers: [AgentAnswer] {
        questions.compactMap { question in
            guard let entry = entries[question.id], entry.isAnswered else { return nil }
            if entry.youDecide { return AgentAnswer(questionID: question.id, youDecide: true) }
            return AgentAnswer(questionID: question.id, choice: entry.choice,
                               text: entry.trimmedText.isEmpty ? nil : entry.trimmedText)
        }
    }

    private func question(_ id: String) -> AgentQuestion? { questions.first { $0.id == id } }
}

/// One question and the answer as the history shows it.
public struct AgentQuestionExchange: Equatable, Sendable {
    public static let youDecide = "You decide"
    public static let notAnswered = "Not answered"

    public let question: String
    public let answer: String
    public init(question: String, answer: String) { self.question = question; self.answer = answer }

    init(_ answered: AgentAnsweredQuestion) {
        question = answered.question
        if answered.youDecide {
            answer = Self.youDecide
        } else {
            let parts = [answered.choice, answered.text].compactMap { $0 }
            answer = parts.isEmpty ? Self.notAnswered : parts.joined(separator: " · ")
        }
    }
}

/// Reads a finished request's ask rounds back out of the saved thread, for the chat history.
public enum AgentQuestionHistory {
    /// One list of exchanges per `ask_user` round the request made, in order. A round whose result is missing,
    /// an error or "Not run" reads "Not answered"; an ask that is still waiting for its result isn't listed yet.
    public static func rounds(in thread: AgentThread, request: Int) -> [[AgentQuestionExchange]] {
        guard thread.requests.indices.contains(request) else { return [] }
        let start = thread.requests[request].firstMessageIndex
        var end = request + 1 < thread.requests.count ? thread.requests[request + 1].firstMessageIndex : thread.messages.count
        // The last finished request ends where a paused one begins, whose rounds aren't history yet.
        if request == thread.requests.count - 1, let paused = thread.pendingRequest { end = min(end, paused.firstMessageIndex) }
        guard start < end, end <= thread.messages.count else { return [] }

        var rounds: [[AgentQuestionExchange]] = []
        for index in start..<end where thread.messages[index].role == .assistant {
            guard index + 1 < thread.messages.count else { continue }
            let reply = thread.messages[index + 1]
            for case .toolUse(let id, AskUser.name, let input, _) in thread.messages[index].content {
                guard case .success(let asked) = AskUser.validate(input) else { continue }
                rounds.append(exchanges(asked: asked, id: id, reply: reply))
            }
        }
        return rounds
    }

    private static func exchanges(asked: [AgentQuestion], id: String, reply: AgentMessage) -> [AgentQuestionExchange] {
        var parsed: [AgentAnsweredQuestion]?
        for case .toolResult(let resultID, let text, let isError, _, _) in reply.content where resultID == id && !isError {
            parsed = AskUser.parseResult(text)
        }
        return asked.map { question in
            guard let match = parsed?.first(where: { $0.id == question.id }) else {
                return AgentQuestionExchange(question: question.question, answer: AgentQuestionExchange.notAnswered)
            }
            return AgentQuestionExchange(match)
        }
    }
}
