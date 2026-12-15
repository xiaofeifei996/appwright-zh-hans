import Foundation

/// Where OpenAI Chat Completions requests go, and how a reasoning model is asked for effort.
public struct OpenAIEndpoint: Hashable, Sendable {
    public enum Reasoning: Hashable, Sendable {
        /// `reasoning_effort: "high"` (OpenAI and OpenAI-format servers).
        case reasoningEffort
        /// `reasoning: {effort: "high"}` (OpenRouter,
        /// https://openrouter.ai/docs/guides/best-practices/reasoning-tokens, checked 2026-12-08).
        case openRouter
    }

    /// The versioned base ("…/v1"); requests go to `baseURL/chat/completions`.
    public let baseURL: URL
    public let reasoning: Reasoning
    /// A custom server may need no key; OpenAI and OpenRouter refuse a request without one before sending it.
    public var requiresKey = true

    public static let openAI = OpenAIEndpoint(baseURL: URL(string: "https://api.openai.com/v1")!, reasoning: .reasoningEffort)
    public static let openRouter = OpenAIEndpoint(baseURL: URL(string: "https://openrouter.ai/api/v1")!, reasoning: .openRouter)
    public static func custom(_ baseURL: URL) -> OpenAIEndpoint {
        OpenAIEndpoint(baseURL: baseURL, reasoning: .reasoningEffort, requiresKey: false)
    }

    public var chatURL: URL { baseURL.appendingPathComponent("chat/completions") }
}

/// Builds OpenAI Chat Completions requests (OpenAI, OpenRouter, Ollama, LM Studio, vLLM, LiteLLM). Shapes from
/// https://developers.openai.com/api/reference/resources/chat/subresources/completions/methods/create (checked
/// 2026-12-08): `role: tool` messages take text only, so a tool result's images move into one user message right after
/// the tool messages, as `image_url` data URIs. No max tokens is sent: many models reject Claude's 64k, so each
/// server applies its own model maximum. Thinking from other providers is never replayed; tools are never strict.
public enum OpenAIChatRequest {
    /// Said in place of an image to a model that can't take images.
    public static let noImageNote = AttachmentExpander.noImageNote

    public static func make(endpoint: OpenAIEndpoint, apiKey: String, model: AgentModel, system: String,
                            messages: [AgentMessage], tools: [ToolSpec]) throws -> URLRequest {
        guard let last = messages.last else { throw AgentError.invalidResponse("no messages") }
        guard last.role == .user else { throw AgentError.invalidResponse("assistant prefill") }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ClaudeRequest.isWellFormed(key) || (key.isEmpty && !endpoint.requiresKey) else {
            throw AgentError.invalidResponse("malformed API key")
        }

        var members: [JSONValue.Member] = [
            .init(key: "model", value: .string(model.id)),
            .init(key: "messages", value: .array([message(role: "system", content: .string(system))]
                                                  + messages.flatMap { encode($0, images: model.supportsImages) })),
            .init(key: "stream", value: .bool(true)),
            .init(key: "stream_options", value: .object(["include_usage": .bool(true)])),
        ]
        if !tools.isEmpty { members.append(.init(key: "tools", value: .array(tools.map(encode)))) }
        if model.isReasoning {
            switch endpoint.reasoning {
            case .reasoningEffort: members.append(.init(key: "reasoning_effort", value: .string("high")))
            case .openRouter: members.append(.init(key: "reasoning", value: .object(["effort": .string("high")])))
            }
        }

        var request = URLRequest(url: endpoint.chatURL)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.httpBody = Data(JSONValue.object(members).serialized().utf8)
        return request
    }

    /// A log-safe description: method, URL, header names and body size. Never the key or the body.
    public static func redactedDescription(_ request: URLRequest) -> String {
        let headers = (request.allHTTPHeaderFields ?? [:]).keys.sorted().map { name in
            name.lowercased() == "authorization" ? "\(name): <redacted>" : name
        }
        return "\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? "?") "
            + "headers=[\(headers.joined(separator: ", "))] body=\(request.httpBody?.count ?? 0)B"
    }

    // MARK: Messages

    private static func message(role: String, content: JSONValue) -> JSONValue {
        .object(["role": .string(role), "content": content])
    }

    private static func encode(_ message: AgentMessage, images: Bool) -> [JSONValue] {
        switch message.role {
        case .assistant: [encodeAssistant(message.content)]
        case .user: encodeUser(message.content, images: images)
        }
    }

    /// Text and tool calls; thinking and other provider blocks are dropped.
    private static func encodeAssistant(_ blocks: [ContentBlock]) -> JSONValue {
        let text = blocks.compactMap { block -> String? in if case .text(let t) = block { t } else { nil } }
            .joined(separator: "\n\n")
        let calls = blocks.compactMap { block -> JSONValue? in
            guard case .toolUse(let id, let name, let input, _) = block else { return nil }
            return .object(["id": .string(id), "type": .string("function"),
                            "function": .object(["name": .string(name),
                                                 "arguments": .string((input ?? .object([])).serialized())])])
        }
        var members: [JSONValue.Member] = [.init(key: "role", value: .string("assistant")),
                                           .init(key: "content", value: text.isEmpty ? .null : .string(text))]
        if !calls.isEmpty { members.append(.init(key: "tool_calls", value: .array(calls))) }
        return .object(members)
    }

    /// Tool results become `role: tool` messages first (the API wants them right after the calls); the rest of the
    /// message (the user's text, attachments, and images moved out of the results) follows as one user message.
    private static func encodeUser(_ blocks: [ContentBlock], images: Bool) -> [JSONValue] {
        var toolMessages: [JSONValue] = []
        var parts: [Part] = []
        for block in blocks {
            switch block {
            case .text(let text):
                parts.append(.text(text))
            case .toolResult(let id, let text, let isError, _, _):
                toolMessages.append(toolMessage(id: id, text: text, isError: isError))
            case .attachment(let ref):
                parts.append(.text("Attachment \(ref.name) (\(ref.kind.rawValue), \(AssetSize.label(ref.bytes)))"))
            case .opaque(let raw) where raw["type"]?.stringValue == "tool_result":
                let (message, moved) = expandedResult(raw)
                toolMessages.append(message)
                if !moved.isEmpty {
                    parts.append(.text("Images from the \(raw["tool_use_id"]?.stringValue ?? "tool") result:"))
                    parts += moved
                }
            case .opaque(let raw) where raw["type"]?.stringValue == "image":
                parts.append(imagePart(raw))
            case .opaque(let raw) where raw["type"]?.stringValue == "text":
                parts.append(.text(raw["text"]?.stringValue ?? ""))
            case .opaque, .toolUse:
                continue
            }
        }
        let resolved = parts.map { images ? $0 : $0.withoutImage }
        guard !resolved.isEmpty else { return toolMessages }
        return toolMessages + [message(role: "user", content: content(resolved))]
    }

    /// An expander's Anthropic-shaped result: its text parts make the tool message, its images move out.
    private static func expandedResult(_ raw: JSONValue) -> (JSONValue, [Part]) {
        guard case .array(let items)? = raw["content"] else {
            return (toolMessage(id: raw["tool_use_id"]?.stringValue ?? "", text: raw["content"]?.stringValue ?? "",
                                isError: raw["is_error"] == .bool(true)), [])
        }
        let text = items.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }.joined(separator: "\n")
        let moved = items.filter { $0["type"]?.stringValue == "image" }.map(imagePart)
        return (toolMessage(id: raw["tool_use_id"]?.stringValue ?? "", text: text, isError: raw["is_error"] == .bool(true)), moved)
    }

    /// `is_error` has no Chat Completions field, so it travels as a prefix.
    private static func toolMessage(id: String, text: String, isError: Bool) -> JSONValue {
        .object(["role": .string("tool"), "tool_call_id": .string(id), "content": .string(isError ? "Error: \(text)" : text)])
    }

    private enum Part {
        case text(String)
        case image(url: String)

        var withoutImage: Part { if case .image = self { .text(OpenAIChatRequest.noImageNote) } else { self } }

        var json: JSONValue {
            switch self {
            case .text(let text): .object(["type": .string("text"), "text": .string(text)])
            case .image(let url): .object(["type": .string("image_url"), "image_url": .object(["url": .string(url)])])
            }
        }
    }

    private static func imagePart(_ block: JSONValue) -> Part {
        let source = block["source"]
        guard let data = source?["data"]?.stringValue else { return .text(noImageNote) }
        return .image(url: "data:\(source?["media_type"]?.stringValue ?? "image/jpeg");base64,\(data)")
    }

    /// Plain text when there are no images, since some local servers only take string content.
    private static func content(_ parts: [Part]) -> JSONValue {
        let texts = parts.compactMap { part -> String? in if case .text(let t) = part { t } else { nil } }
        if texts.count == parts.count { return .string(texts.joined(separator: "\n\n")) }
        return .array(parts.map(\.json))
    }

    private static func encode(_ tool: ToolSpec) -> JSONValue {
        .object(["type": .string("function"),
                 "function": .object(["name": .string(tool.name), "description": .string(tool.description),
                                      "parameters": tool.inputSchema])])
    }
}
