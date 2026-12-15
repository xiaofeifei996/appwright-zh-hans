import Foundation

/// Folds OpenAI Chat Completions SSE chunks into an `AgentTurn` (OpenAI, OpenRouter and OpenAI-format servers).
/// Shapes from https://developers.openai.com/api/reference/resources/chat/subresources/completions/methods/create
/// (checked 2026-12-08): `choices[0].delta.content`, `delta.tool_calls[]` fragments keyed by `index` (the `id` and
/// `function.name` arrive on a call's first fragment, `function.arguments` in pieces), `finish_reason`, and with
/// `stream_options.include_usage` a last chunk with empty `choices` and `usage`. Reasoning text (`reasoning_content`,
/// or OpenRouter's `reasoning`) is shown live and not kept: it is never replayed.
public struct OpenAIStreamAccumulator {
    private struct Call {
        var id: String?
        var name: String?
        var arguments = ""
        var started = false
    }

    private var text = ""
    /// Calls by stream index, in first-seen order.
    private var calls: [Int: Call] = [:]
    private var order: [Int] = []
    private var model: String?
    private var usage: TokenUsage?
    private var finishReason: String?
    private var done = false
    private var scanners: [Int: PartialToolInputScanner] = [:]
    private var throttle: ToolInputThrottle

    public init(throttle: ToolInputThrottle = ToolInputThrottle()) { self.throttle = throttle }

    public mutating func apply(_ event: SSEEvent, onDelta: (AgentDelta) -> Void = { _ in }) throws {
        let data = event.data.trimmingCharacters(in: .whitespaces)
        if data == "[DONE]" { done = true; return }
        let json: JSONValue
        do { json = try JSONValue.parse(data) } catch { throw AgentError.invalidResponse("unparseable stream event") }
        if let error = json["error"] {
            // A mid-stream failure (OpenRouter sends these after a 200). Reported like an HTTP error body.
            throw AgentError.http(status: error["code"]?.intValue ?? 0, body: data)
        }
        if let served = json["model"]?.stringValue, !served.isEmpty { model = served }
        if let value = json["usage"], value != .null { applyUsage(value) }
        guard case .array(let choices)? = json["choices"], let choice = choices.first else { return }
        if let delta = choice["delta"] { applyDelta(delta, onDelta: onDelta) }
        if let reason = choice["finish_reason"]?.stringValue { finish(reason, onDelta: onDelta) }
    }

    public func finish() throws -> AgentTurn {
        guard let finishReason else { throw AgentError.invalidResponse("stream ended early") }
        var content: [ContentBlock] = text.isEmpty ? [] : [.text(text)]
        for (position, index) in order.enumerated() {
            guard let call = calls[index] else { continue }
            let raw = call.arguments
            let input = raw.isEmpty ? JSONValue.object([]) : try? JSONValue.parse(raw)
            content.append(.toolUse(id: call.id ?? Self.syntheticID(position), name: call.name ?? "", input: input, rawInput: raw))
        }
        return AgentTurn(content: content, stopReason: Self.stopReason(finishReason), usage: usage ?? TokenUsage(),
                         servedModel: model ?? "", usageMissing: usage == nil)
    }

    // MARK: Chunks

    private mutating func applyDelta(_ delta: JSONValue, onDelta: (AgentDelta) -> Void) {
        for key in ["reasoning_content", "reasoning"] {
            if let piece = delta[key]?.stringValue, !piece.isEmpty { onDelta(.thinking(piece)) }
        }
        if let piece = delta["content"]?.stringValue, !piece.isEmpty {
            text += piece
            onDelta(.text(piece))
        }
        guard case .array(let fragments)? = delta["tool_calls"] else { return }
        for (position, fragment) in fragments.enumerated() { applyFragment(fragment, position: position, onDelta: onDelta) }
    }

    /// Keyed by `index`; a server that leaves it out is matched by `id`, then by position in the chunk.
    private mutating func applyFragment(_ fragment: JSONValue, position: Int, onDelta: (AgentDelta) -> Void) {
        let id = fragment["id"]?.stringValue
        let index = fragment["index"]?.intValue
            ?? id.flatMap { id in calls.first { $0.value.id == id }?.key }
            ?? (id == nil ? order.last : nil)
            ?? (order.max().map { $0 + 1 } ?? position)
        var call = calls[index] ?? Call()
        if calls[index] == nil { order.append(index) }
        if call.id == nil, let id, !id.isEmpty { call.id = id }
        if call.name == nil, let name = fragment["function"]?["name"]?.stringValue, !name.isEmpty { call.name = name }
        let piece = fragment["function"]?["arguments"]?.stringValue ?? ""
        call.arguments += piece
        if !call.started, let name = call.name {
            call.started = true
            onDelta(.toolStart(name: name))
            if ToolInputPreview.streamedTools.contains(name) { scanners[index] = PartialToolInputScanner() }
        }
        calls[index] = call
        if let name = call.name, !piece.isEmpty { preview(piece, index: index, tool: name, isFinal: false, onDelta: onDelta) }
    }

    private mutating func finish(_ reason: String, onDelta: (AgentDelta) -> Void) {
        finishReason = reason
        for index in order where scanners[index] != nil {
            if let name = calls[index]?.name { preview("", index: index, tool: name, isFinal: true, onDelta: onDelta) }
            scanners[index] = nil
        }
    }

    private mutating func preview(_ piece: String, index: Int, tool: String, isFinal: Bool, onDelta: (AgentDelta) -> Void) {
        scanners[index]?.feed(piece)
        guard let scanner = scanners[index] else { return }
        let preview = ToolInputPreview(index: index, tool: tool, name: scanner.name, tailLines: scanner.tailLines,
                                       lineCount: scanner.lineCount, isFinal: isFinal, contents: scanner.contents)
        guard !preview.isEmpty, let allowed = throttle.offer(preview) else { return }
        onDelta(.toolInput(allowed))
    }

    /// Cached prompt tokens are part of `prompt_tokens`: they move to cache reads.
    private mutating func applyUsage(_ value: JSONValue) {
        let prompt = value["prompt_tokens"]?.intValue ?? 0
        let cached = min(value["prompt_tokens_details"]?["cached_tokens"]?.intValue ?? 0, prompt)
        usage = TokenUsage(input: prompt - cached, output: value["completion_tokens"]?.intValue ?? 0, cacheRead: cached)
    }

    static func stopReason(_ reason: String) -> StopReason {
        switch reason {
        case "stop": .endTurn
        case "tool_calls", "function_call": .toolUse
        case "length": .maxTokens
        case "content_filter": .refusal(category: "content_filter")
        default: .other(reason)
        }
    }

    /// For servers that send calls without an ID. Stable for the turn, so the result can answer it.
    static func syntheticID(_ position: Int) -> String { "call_\(position)" }
}
