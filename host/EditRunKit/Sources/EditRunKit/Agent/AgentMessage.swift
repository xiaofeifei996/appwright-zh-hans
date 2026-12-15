import Foundation

public enum ContentBlock: Equatable, Sendable {
    case text(String)
    /// `input` is nil when the streamed JSON didn't parse (e.g. truncated by `max_tokens`).
    case toolUse(id: String, name: String, input: JSONValue?, rawInput: String)
    /// `attachment` is set when the result carries a user's image (`view_attachment`); the bytes are added when the
    /// request is sent, so the thread keeps only the reference.
    /// `screenshots` are the images of the app's screen a `run` result carries (P-11: up to 3, in order), kept the same way.
    case toolResult(toolUseID: String, text: String, isError: Bool, attachment: AttachmentRef? = nil,
                    screenshots: [ScreenshotRef] = [])
    /// A file the user attached to a message, by reference. Expanded to image or text blocks when the request is sent.
    case attachment(AttachmentRef)
    /// A provider block (thinking, redacted thinking, ...) carried verbatim and sent back unchanged.
    case opaque(JSONValue)
}

public struct AgentMessage: Equatable, Sendable {
    public enum Role: String, Sendable { case user, assistant }
    public let role: Role
    public let content: [ContentBlock]
    public init(role: Role, content: [ContentBlock]) { self.role = role; self.content = content }
}

public struct ToolSpec: Equatable, Sendable {
    public let name: String
    public let description: String
    public let inputSchema: JSONValue
    public init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name; self.description = description; self.inputSchema = inputSchema
    }
}

public enum StopReason: Equatable, Sendable {
    case endTurn, toolUse, maxTokens
    case refusal(category: String?)
    case pauseTurn
    case other(String)
}

public struct TokenUsage: Equatable, Sendable, Codable {
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheWrite: Int
    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0) {
        self.input = input; self.output = output; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite
    }
    /// The turn's prompt as sent: fresh input plus cached reads and writes. The thread's context size.
    public var context: Int { input + cacheRead + cacheWrite }
    public static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input + b.input, output: a.output + b.output,
                   cacheRead: a.cacheRead + b.cacheRead, cacheWrite: a.cacheWrite + b.cacheWrite)
    }
}

/// Reported when a request only succeeded after the API was told to drop thinking blocks it couldn't verify
/// against the conversation prefix (the signature-rejection safety net).
public struct ThinkingDrop: Equatable, Sendable {
    /// The `anthropic-thinking-prefix-mismatch` response header, if the API sent one.
    public let prefixMismatch: String?
    /// The `input_transformations` the API reported (header or `message_start`), as JSON text.
    public let inputTransformations: String?
    public init(prefixMismatch: String? = nil, inputTransformations: String? = nil) {
        self.prefixMismatch = prefixMismatch; self.inputTransformations = inputTransformations
    }
    /// One line for the request log.
    public var detail: String {
        [prefixMismatch.map { "prefix mismatch: \($0)" }, inputTransformations.map { "input transformations: \($0)" }]
            .compactMap { $0 }.joined(separator: "; ")
    }
}

extension Array where Element == AgentMessage {
    /// A signature rejection only matters if a signed thinking block was sent in the conversation.
    var containsThinking: Bool {
        contains { message in
            message.content.contains { block in
                guard case .opaque(let value) = block else { return false }
                return ["thinking", "redacted_thinking"].contains(value["type"]?.stringValue)
            }
        }
    }
}

extension AgentError {
    /// HTTP 400 "Invalid `signature` in `thinking` block": the conversation prefix no longer matches the one
    /// the thinking blocks were signed against.
    var isThinkingSignatureRejection: Bool {
        guard case .http(400, let body) = self else { return false }
        let text = body.lowercased()
        return text.contains("signature") && text.contains("thinking")
    }

    /// A 400 for a prompt longer than the model's context window: Anthropic and DeepSeek ("prompt is too long: N tokens
    /// > M maximum"), OpenAI (`context_length_exceeded`, "maximum context length is N tokens") and servers that copy it.
    var isPromptTooLong: Bool {
        guard case .http(400, let body) = self else { return false }
        let text = body.lowercased()
        return ["prompt is too long", "context_length_exceeded", "maximum context length"].contains { text.contains($0) }
    }

    /// The API's own message from an error body (`error.message`), or the trimmed body when it isn't that shape.
    var apiMessage: String? {
        guard case .http(_, let body) = self else { return nil }
        if let json = try? JSONValue.parse(body), let message = json["error"]?["message"]?.stringValue { return message }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(500))
    }
}

public struct AgentTurn: Equatable, Sendable {
    public let content: [ContentBlock]
    public let stopReason: StopReason
    public let usage: TokenUsage
    /// The model that actually served the turn (server-side fallbacks can differ from the one requested).
    public let servedModel: String
    /// Set when the turn was only served after the thinking-drop retry.
    public let thinkingDrop: ThinkingDrop?
    /// The server sent no usage (some local servers don't): the zero usage is unknown, so the turn is unpriced.
    public let usageMissing: Bool
    public init(content: [ContentBlock], stopReason: StopReason, usage: TokenUsage, servedModel: String,
                thinkingDrop: ThinkingDrop? = nil, usageMissing: Bool = false) {
        self.content = content; self.stopReason = stopReason; self.usage = usage; self.servedModel = servedModel
        self.thinkingDrop = thinkingDrop; self.usageMissing = usageMissing
    }

    public func recordingThinkingDrop(_ drop: ThinkingDrop) -> AgentTurn {
        AgentTurn(content: content, stopReason: stopReason, usage: usage, servedModel: servedModel, thinkingDrop: drop,
                  usageMissing: usageMissing)
    }
}

/// Live events for the run log, emitted while a turn streams.
public enum AgentDelta: Equatable, Sendable {
    case text(String)
    case thinking(String)
    case toolStart(name: String)
    /// A failed attempt is about to be retried: drop output received since the turn began.
    case reset
    /// A tool call's input is partway through streaming (throttled; see `ToolInputThrottle`). Not persisted.
    case toolInput(ToolInputPreview)
}
