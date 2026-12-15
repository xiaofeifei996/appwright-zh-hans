import Foundation

/// Folds Anthropic Messages SSE events into an `AgentTurn`. The only place that knows the stream format.
public struct ClaudeStreamAccumulator {
    private enum Block {
        case text(String)
        /// Thinking blocks keep the start block's member order; text and signature are filled in by deltas.
        case thinking(members: [JSONValue.Member], text: String, signature: String?)
        case toolUse(id: String, name: String, json: String)
        case other(JSONValue)
    }

    private var blocks: [Int: Block] = [:]
    private var model: String?
    /// `message_start`'s `input_transformations`, when the API reports any, as JSON text.
    public private(set) var inputTransformations: String?
    private var usage = TokenUsage()
    private var stopReason: StopReason?
    private var stopped = false
    /// One scanner per streaming call of a tool in `ToolInputPreview.streamedTools`, by content block index.
    private var scanners: [Int: PartialToolInputScanner] = [:]
    private var throttle: ToolInputThrottle

    public init(throttle: ToolInputThrottle = ToolInputThrottle()) { self.throttle = throttle }

    public mutating func apply(_ event: SSEEvent, onDelta: (AgentDelta) -> Void = { _ in }) throws {
        let json: JSONValue
        do { json = try JSONValue.parse(event.data) }
        catch { throw AgentError.invalidResponse("unparseable stream event") }

        switch json["type"]?.stringValue {
        case "message_start": try messageStart(json)
        case "content_block_start": try blockStart(json, onDelta: onDelta)
        case "content_block_delta": try blockDelta(json, onDelta: onDelta)
        case "content_block_stop": blockStop(json, onDelta: onDelta)
        case "message_delta": messageDelta(json)
        case "message_stop": stopped = true
        case "error":
            if json["error"]?["type"]?.stringValue == "overloaded_error" { throw AgentError.overloaded }
            throw AgentError.http(status: 0, body: event.data)
        default: break // ping and unknown event types
        }
    }

    public func finish() throws -> AgentTurn {
        guard stopped, let stopReason, let model else { throw AgentError.invalidResponse("stream ended early") }
        let content = blocks.keys.sorted().compactMap { blocks[$0] }.map(Self.contentBlock)
        return AgentTurn(content: content, stopReason: stopReason, usage: usage, servedModel: model)
    }

    // MARK: Events

    private mutating func messageStart(_ json: JSONValue) throws {
        guard let message = json["message"], let model = message["model"]?.stringValue else {
            throw AgentError.invalidResponse("message_start without a model")
        }
        self.model = model
        inputTransformations = message["input_transformations"]?.serialized()
        applyUsage(message["usage"])
    }

    private mutating func blockStart(_ json: JSONValue, onDelta: (AgentDelta) -> Void) throws {
        guard let index = json["index"]?.intValue, let block = json["content_block"] else {
            throw AgentError.invalidResponse("malformed content_block_start")
        }
        switch block["type"]?.stringValue {
        case "text":
            blocks[index] = .text(block["text"]?.stringValue ?? "")
        case "thinking":
            guard case .object(let members) = block else { throw AgentError.invalidResponse("malformed thinking block") }
            blocks[index] = .thinking(members: members, text: block["thinking"]?.stringValue ?? "",
                                      signature: block["signature"]?.stringValue)
        case "tool_use":
            guard let id = block["id"]?.stringValue, let name = block["name"]?.stringValue else {
                throw AgentError.invalidResponse("malformed tool_use block")
            }
            blocks[index] = .toolUse(id: id, name: name, json: "")
            if ToolInputPreview.streamedTools.contains(name) { scanners[index] = PartialToolInputScanner() }
            onDelta(.toolStart(name: name))
        default:
            blocks[index] = .other(block)
        }
    }

    private mutating func blockDelta(_ json: JSONValue, onDelta: (AgentDelta) -> Void) throws {
        guard let index = json["index"]?.intValue, let delta = json["delta"], let block = blocks[index] else {
            throw AgentError.invalidResponse("delta for an unknown content block")
        }
        switch (block, delta["type"]?.stringValue) {
        case (.text(let text), "text_delta"):
            let piece = delta["text"]?.stringValue ?? ""
            blocks[index] = .text(text + piece)
            onDelta(.text(piece))
        case (.thinking(let members, let text, let signature), "thinking_delta"):
            let piece = delta["thinking"]?.stringValue ?? ""
            blocks[index] = .thinking(members: members, text: text + piece, signature: signature)
            onDelta(.thinking(piece))
        case (.thinking(let members, let text, let signature), "signature_delta"):
            blocks[index] = .thinking(members: members, text: text,
                                      signature: (signature ?? "") + (delta["signature"]?.stringValue ?? ""))
        case (.toolUse(let id, let name, let json), "input_json_delta"):
            let piece = delta["partial_json"]?.stringValue ?? ""
            blocks[index] = .toolUse(id: id, name: name, json: json + piece)
            preview(piece, index: index, tool: name, isFinal: false, onDelta: onDelta)
        default:
            throw AgentError.invalidResponse("unexpected delta type for block \(index)")
        }
    }

    private mutating func blockStop(_ json: JSONValue, onDelta: (AgentDelta) -> Void) {
        guard let index = json["index"]?.intValue, case .toolUse(_, let name, _)? = blocks[index],
              scanners[index] != nil else { return }
        preview("", index: index, tool: name, isFinal: true, onDelta: onDelta)
        scanners[index] = nil
    }

    /// Feeds a chunk to the call's scanner and passes the preview on if the throttle lets it through. Previews are
    /// only for the live card, so a call with nothing to show yet sends none, and a scan problem never fails the turn.
    private mutating func preview(_ piece: String, index: Int, tool: String, isFinal: Bool,
                                  onDelta: (AgentDelta) -> Void) {
        // Mutate in place: copying the scanner out and back would copy its whole buffer on every chunk.
        scanners[index]?.feed(piece)
        guard let scanner = scanners[index] else { return }
        let preview = ToolInputPreview(index: index, tool: tool, name: scanner.name, tailLines: scanner.tailLines,
                                       lineCount: scanner.lineCount, isFinal: isFinal,
                                       contents: scanner.contents)
        guard !preview.isEmpty, let allowed = throttle.offer(preview) else { return }
        onDelta(.toolInput(allowed))
    }

    private mutating func messageDelta(_ json: JSONValue) {
        if let reason = json["delta"]?["stop_reason"]?.stringValue {
            let category = (json["delta"]?["stop_details"] ?? json["stop_details"])?["category"]?.stringValue
            stopReason = switch reason {
            case "end_turn": .endTurn
            case "tool_use": .toolUse
            case "max_tokens": .maxTokens
            case "pause_turn": .pauseTurn
            case "refusal": .refusal(category: category)
            default: .other(reason)
            }
        }
        applyUsage(json["usage"])
    }

    /// Usage fields are cumulative, so a later value replaces an earlier one.
    private mutating func applyUsage(_ value: JSONValue?) {
        guard let value else { return }
        if let n = value["input_tokens"]?.intValue { usage.input = n }
        if let n = value["output_tokens"]?.intValue { usage.output = n }
        if let n = value["cache_read_input_tokens"]?.intValue { usage.cacheRead = n }
        if let n = value["cache_creation_input_tokens"]?.intValue { usage.cacheWrite = n }
    }

    private static func contentBlock(_ block: Block) -> ContentBlock {
        switch block {
        case .text(let text):
            return .text(text)
        case .thinking(var members, let text, let signature):
            set("thinking", .string(text), in: &members)
            if let signature { set("signature", .string(signature), in: &members) }
            return .opaque(.object(members))
        case .toolUse(let id, let name, let json):
            let parsed = json.isEmpty ? JSONValue.object([]) : try? JSONValue.parse(json)
            return .toolUse(id: id, name: name, input: parsed, rawInput: json)
        case .other(let raw):
            return .opaque(raw)
        }
    }

    private static func set(_ key: String, _ value: JSONValue, in members: inout [JSONValue.Member]) {
        if let i = members.firstIndex(where: { $0.key == key }) {
            members[i] = .init(key: key, value: value)
        } else {
            members.append(.init(key: key, value: value))
        }
    }
}
