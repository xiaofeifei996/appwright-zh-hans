import Foundation

/// Builds Anthropic Messages API requests. The only place that knows the request wire format.
public enum ClaudeRequest {
    static let apiVersion = "2023-06-01"
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    /// Lets a request say what to do with thinking blocks signed against a different conversation prefix.
    static let thinkingBindingBeta = "thinking-binding-controls-2026-08-01"
    static let maxTokens = 64_000
    /// The API rejects a request with more than 20 `strict: true` tools ("Too many strict tools (22). The maximum
    /// number of strict tools supported is 20"). `AgentTools.strictToolNames` declares which tools opt in; this cap
    /// is the backstop, applied here so a thread's frozen tool list can't exceed it either.
    static let maxStrictTools = 20
    // Two more per-request limits on strict schemas, 24 optional and 16 union-typed parameters, are `StrictSchemaBudget`.

    public static func make(apiKey: String, model: AgentModel, system: String,
                            messages: [AgentMessage], tools: [ToolSpec],
                            dropMismatchedThinking: Bool = false, endpoint: ClaudeEndpoint = .anthropic) throws -> URLRequest {
        guard let last = messages.last else { throw AgentError.invalidResponse("no messages") }
        guard last.role == .user else { throw AgentError.invalidResponse("assistant prefill") }
        guard endpoint.isAnthropic else {
            return try makeForOtherHost(apiKey: apiKey, model: model, system: system, messages: messages, tools: tools,
                                        endpoint: endpoint)
        }

        let ephemeral: JSONValue = .object(["type": .string("ephemeral")])
        let body: JSONValue = .object([
            "model": .string(model.id),
            "max_tokens": .int(maxTokens),
            "stream": .bool(true),
            // "summarized" returns short reasoning summaries for the live log; thinking is billed the same either way.
            "thinking": thinking(dropMismatched: dropMismatchedThinking),
            "output_config": .object(["effort": .string("high")]),
            "tool_choice": .object(["type": .string("auto")]),
            "fallbacks": .string("default"),
            "system": .array([.object([
                "type": .string("text"), "text": .string(system), "cache_control": ephemeral,
            ])]),
            "tools": .array(encodeTools(tools, cacheControl: ephemeral)),
            "messages": .array(encode(messages, cacheControl: ephemeral)),
        ])

        var request = try baseRequest(url: endpoint.messagesURL, method: "POST", apiKey: apiKey)
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(dropMismatchedThinking ? [fallbackBeta, thinkingBindingBeta].joined(separator: ",") : fallbackBeta,
                         forHTTPHeaderField: "anthropic-beta")
        request.httpBody = Data(body.serialized().utf8)
        return request
    }

    /// The thinking setting. With `dropMismatched`, blocks whose signature belongs to another conversation prefix are
    /// dropped by the API instead of failing the request.
    private static func thinking(dropMismatched: Bool) -> JSONValue {
        var members: [JSONValue.Member] = [.init(key: "type", value: .string("adaptive")),
                                           .init(key: "display", value: .string("summarized"))]
        if dropMismatched {
            members.append(.init(key: "block_binding", value: .object([
                "prefix_mismatch_behavior": .string("drop_block"),
            ])))
        }
        return .object(members)
    }

    /// The same request for a Claude-format host that isn't Anthropic (DeepSeek, a custom server): none of Anthropic's
    /// own extras (beta headers, `fallbacks`, strict tools, `cache_control`, `eager_input_streaming`, `drop_block`),
    /// and the host's own thinking and effort settings. Thinking blocks the host returned are sent back as they came.
    private static func makeForOtherHost(apiKey: String, model: AgentModel, system: String, messages: [AgentMessage],
                                         tools: [ToolSpec], endpoint: ClaudeEndpoint) throws -> URLRequest {
        var members: [JSONValue.Member] = [
            .init(key: "model", value: .string(model.id)),
            .init(key: "max_tokens", value: .int(maxTokens)),
            .init(key: "stream", value: .bool(true)),
        ]
        if endpoint.thinking == .enabled {
            members.append(.init(key: "thinking", value: .object(["type": .string("enabled")])))
        }
        if endpoint.sendsEffort {
            members.append(.init(key: "output_config", value: .object(["effort": .string("high")])))
        }
        members += [
            .init(key: "tool_choice", value: .object(["type": .string("auto")])),
            .init(key: "system", value: .array([.object(["type": .string("text"), "text": .string(system)])])),
            .init(key: "tools", value: .array(tools.map { tool in
                .object(["name": .string(tool.name), "description": .string(tool.description), "input_schema": tool.inputSchema])
            })),
            .init(key: "messages", value: .array(messages.map { message in
                .object(["role": .string(message.role.rawValue), "content": .array(message.content.map(encode))])
            })),
        ]
        var request = try baseRequest(url: endpoint.messagesURL, method: "POST", apiKey: apiKey, keyOptional: !endpoint.requiresKey)
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = Data(JSONValue.object(members).serialized().utf8)
        return request
    }

    /// A log-safe description: method, URL, header names and body size. Never the key or the body.
    public static func redactedDescription(_ request: URLRequest) -> String {
        let headers = (request.allHTTPHeaderFields ?? [:]).keys.sorted().map { name in
            name.lowercased() == "x-api-key" ? "\(name): <redacted>" : name
        }
        return "\(request.httpMethod ?? "GET") \(request.url?.absoluteString ?? "?") "
            + "headers=[\(headers.joined(separator: ", "))] body=\(request.httpBody?.count ?? 0)B"
    }

    // MARK: Internals

    /// `keyOptional`: a custom server may need no key; an empty key then sends no key header.
    private static func baseRequest(url: URL, method: String, apiKey: String, keyOptional: Bool = false) throws -> URLRequest {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isWellFormed(key) || (keyOptional && key.isEmpty) else { throw AgentError.invalidResponse("malformed API key") }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpMethod = method
        if !key.isEmpty { request.setValue(key, forHTTPHeaderField: "x-api-key") }
        request.setValue(apiVersion, forHTTPHeaderField: "anthropic-version")
        return request
    }

    /// Visible ASCII only: keeps stray whitespace and control characters out of a header value.
    /// Expects a key already trimmed of surrounding whitespace.
    public static func isWellFormed(_ key: String) -> Bool {
        !key.isEmpty && key.unicodeScalars.allSatisfy { (0x21...0x7E).contains($0.value) }
    }

    /// Strictness is decided here, by tool name, not stored with the spec: a thread's frozen tool list (saved before the
    /// policy existed) is fixed on replay with no migration. Names outside the policy are not strict.
    private static func encodeTools(_ tools: [ToolSpec], cacheControl: JSONValue) -> [JSONValue] {
        let strict = strictToolIndices(tools)
        return tools.enumerated().map { index, tool in
            encode(tool, strict: strict.contains(index), cached: index == tools.count - 1, cacheControl: cacheControl)
        }
    }

    /// Which tools go out strict: the policy's tools up to `maxStrictTools`, then, while the strict schemas together
    /// exceed the optional or union budget, the lowest-priority tool that adds to the exceeded budget drops to
    /// non-strict (its input is validated on our side anyway).
    static func strictToolIndices(_ tools: [ToolSpec]) -> Set<Int> {
        var strict = tools.indices.filter { AgentTools.strictToolNames.contains(tools[$0].name) }.prefix(maxStrictTools).map { $0 }
        let costs = Dictionary(uniqueKeysWithValues: strict.map { ($0, StrictSchemaBudget(schema: closed(tools[$0].inputSchema))) })
        func total() -> StrictSchemaBudget { strict.reduce(StrictSchemaBudget()) { $0 + costs[$1]! } }
        while !total().fits {
            let sum = total()
            let relieves = strict.filter {
                let cost = costs[$0]!
                return (sum.optional > StrictSchemaBudget.maxOptional && cost.optional > 0)
                    || (sum.union > StrictSchemaBudget.maxUnion && cost.union > 0)
            }
            guard let drop = relieves.max(by: { AgentTools.strictPriority(of: tools[$0].name) < AgentTools.strictPriority(of: tools[$1].name) })
            else { break }
            strict.removeAll { $0 == drop }
        }
        return Set(strict)
    }

    private static func encode(_ tool: ToolSpec, strict: Bool, cached: Bool, cacheControl: JSONValue) -> JSONValue {
        var members: [JSONValue.Member] = [
            .init(key: "name", value: .string(tool.name)),
            .init(key: "description", value: .string(tool.description)),
            .init(key: "input_schema", value: closed(tool.inputSchema)),
            .init(key: "eager_input_streaming", value: .bool(true)),
        ]
        if strict { members.insert(.init(key: "strict", value: .bool(true)), at: 3) }
        if cached { members.append(.init(key: "cache_control", value: cacheControl)) }
        return .object(members)
    }

    /// Strict tools need a closed schema: `additionalProperties: false` and an explicit `required`.
    private static func closed(_ schema: JSONValue) -> JSONValue {
        guard case .object(var members) = schema else { return schema }
        if !members.contains(where: { $0.key == "additionalProperties" }) {
            members.append(.init(key: "additionalProperties", value: .bool(false)))
        }
        if !members.contains(where: { $0.key == "required" }) {
            members.append(.init(key: "required", value: .array([])))
        }
        return .object(members)
    }

    /// The third cache breakpoint (system and the last tool are the others; the API allows four): the last block of
    /// the last message, so each turn reads the whole conversation so far from the cache.
    private static func encode(_ messages: [AgentMessage], cacheControl: JSONValue) -> [JSONValue] {
        messages.enumerated().map { index, message in
            encode(message, cachedLastBlock: index == messages.count - 1 ? cacheControl : nil)
        }
    }

    private static func encode(_ message: AgentMessage, cachedLastBlock cacheControl: JSONValue?) -> JSONValue {
        let blocks = message.content.map(encode)
        let content = cacheControl.map { marked(blocks, lastWith: $0) } ?? blocks
        return .object(["role": .string(message.role.rawValue), "content": .array(content)])
    }

    private static func marked(_ blocks: [JSONValue], lastWith cacheControl: JSONValue) -> [JSONValue] {
        guard case .object(var members)? = blocks.last else { return blocks }
        members.removeAll { $0.key == "cache_control" }
        members.append(.init(key: "cache_control", value: cacheControl))
        return Array(blocks.dropLast()) + [.object(members)]
    }

    private static func encode(_ block: ContentBlock) -> JSONValue {
        switch block {
        case .text(let text):
            .object(["type": .string("text"), "text": .string(text)])
        case .toolUse(let id, let name, let input, _):
            .object(["type": .string("tool_use"), "id": .string(id), "name": .string(name),
                     "input": input ?? .object([])])
        case .toolResult(let id, let text, let isError, _, _):
            .object(["type": .string("tool_result"), "tool_use_id": .string(id),
                     "content": .string(text), "is_error": .bool(isError)])
        case .attachment(let ref):
            // `AttachmentExpander` turns these into real blocks before a request is built; this is only a safe fallback.
            .object(["type": .string("text"),
                     "text": .string("Attachment \(ref.name) (\(ref.kind.rawValue), \(AssetSize.label(ref.bytes)))")])
        case .opaque(let raw):
            raw
        }
    }
}
