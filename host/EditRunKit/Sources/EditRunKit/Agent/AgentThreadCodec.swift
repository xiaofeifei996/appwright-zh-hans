import Foundation

public enum AgentThreadError: Error, Equatable, Sendable {
    case corrupt(String)
    case unsupportedSchema(Int)
    case invalidStructure(String)
}

/// Reads and writes `thread.json` through `JSONValue`, never `Codable`: `JSONValue`'s Codable form loses object
/// key order, which would alter opaque thinking blocks that must be re-sent byte-for-byte.
public enum AgentThreadCodec {
    /// A thread can far exceed the 2 MB limit meant for tool input; it is a local file the app wrote itself.
    public static let maxBytes = 256 * 1024 * 1024

    /// Reads a thread file, refusing one larger than `maxBytes` without loading all of it.
    public static func read(from url: URL, maxBytes: Int = AgentThreadCodec.maxBytes) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw AgentThreadError.corrupt("file larger than \(maxBytes) bytes") }
        return data
    }

    // MARK: Encode

    public static func encode(_ thread: AgentThread) throws -> Data {
        var members: [JSONValue.Member] = [
            .init(key: "schema", value: .int(thread.schema)),
            .init(key: "model", value: .string(thread.model)),
            // Additive, so the schema stays 1; a thread without it is Anthropic's.
            .init(key: "provider", value: .string(thread.provider.rawValue)),
            .init(key: "messages", value: .array(thread.messages.map(encode))),
            .init(key: "requests", value: try requestsValue(thread.requests)),
            .init(key: "baselineHashes", value: thread.baselineHashes.map(hashesValue) ?? .null),
            .init(key: "contextTokens", value: .int(thread.contextTokens)),
            .init(key: "nextSnapshot", value: .int(thread.nextSnapshot)),
        ]
        if let pending = thread.pendingRequest {
            members.append(.init(key: "pendingRequest", value: try codableValue(pending)))
        }
        if let open = thread.openRequest {
            members.append(.init(key: "openRequest", value: try codableValue(open)))
        }
        if let failed = thread.failedRequest {
            members.append(.init(key: "failedRequest", value: try codableValue(failed)))
        }
        if thread.dropsMismatchedThinking { members.append(.init(key: "dropMismatchedThinking", value: .bool(true))) }
        if let prefix = thread.prefix { members.append(.init(key: "prefix", value: encode(prefix))) }
        if let settings = thread.buildSettings { members.append(.init(key: "buildSettings", value: try codableValue(settings))) }
        return Data(JSONValue.object(members).serialized().utf8)
    }

    private static func encode(_ prefix: AgentPrefix) -> JSONValue {
        .object([.init(key: "system", value: .string(prefix.system)),
                 .init(key: "tools", value: .array(prefix.tools.map { tool in
                     .object([.init(key: "name", value: .string(tool.name)),
                              .init(key: "description", value: .string(tool.description)),
                              .init(key: "input_schema", value: tool.inputSchema)])
                 }))])
    }

    private static func decodePrefix(_ value: JSONValue?) throws -> AgentPrefix? {
        switch value {
        case nil, .null?: return nil
        case let value?:
            let tools = try array("tools", in: value).map { tool -> ToolSpec in
                guard let schema = tool["input_schema"] else { throw AgentThreadError.corrupt("missing tool input_schema") }
                return ToolSpec(name: try string("name", in: tool), description: try string("description", in: tool),
                                inputSchema: schema)
            }
            return AgentPrefix(system: try string("system", in: value), tools: tools)
        }
    }

    private static func encode(_ message: AgentMessage) -> JSONValue {
        .object([.init(key: "role", value: .string(message.role.rawValue)),
                 .init(key: "content", value: .array(message.content.map(encode)))])
    }

    private static func encode(_ block: ContentBlock) -> JSONValue {
        switch block {
        case .text(let text):
            return .object(["type": .string("text"), "text": .string(text)])
        case .toolUse(let id, let name, let input, let rawInput):
            var members: [JSONValue.Member] = [.init(key: "type", value: .string("tool_use")),
                                               .init(key: "id", value: .string(id)),
                                               .init(key: "name", value: .string(name))]
            if let input { members.append(.init(key: "input", value: input)) }
            members.append(.init(key: "raw_input", value: .string(rawInput)))
            return .object(members)
        case .toolResult(let id, let text, let isError, let attachment, let screenshots):
            var members: [JSONValue.Member] = [.init(key: "type", value: .string("tool_result")),
                                               .init(key: "tool_use_id", value: .string(id)),
                                               .init(key: "text", value: .string(text)),
                                               .init(key: "is_error", value: .bool(isError))]
            if let attachment { members.append(.init(key: "attachment", value: encode(attachment))) }
            // One image keeps the single-screenshot key older builds read; several go in an array.
            if screenshots.count == 1 { members.append(.init(key: "screenshot", value: encode(screenshots[0]))) }
            if screenshots.count > 1 { members.append(.init(key: "screenshots", value: .array(screenshots.map(encode)))) }
            return .object(members)
        case .attachment(let ref):
            return .object([.init(key: "type", value: .string("attachment"))] + objectMembers(of: encode(ref)))
        case .opaque(let value):
            return .object(["type": .string("opaque"), "value": value])
        }
    }

    private static func encode(_ ref: ScreenshotRef) -> JSONValue {
        var members: [JSONValue.Member] = [.init(key: "run", value: .string(ref.run)), .init(key: "file", value: .string(ref.file)),
                                           .init(key: "bytes", value: .int(ref.bytes)), .init(key: "width", value: .int(ref.width)),
                                           .init(key: "height", value: .int(ref.height))]
        if let screen = ref.screen { members.append(.init(key: "screen", value: .string(screen))) }
        return .object(members)
    }

    private static func decodeScreenshot(_ value: JSONValue) throws -> ScreenshotRef {
        guard let bytes = value["bytes"]?.intValue, let width = value["width"]?.intValue,
              let height = value["height"]?.intValue else { throw AgentThreadError.corrupt("bad screenshot") }
        return ScreenshotRef(run: try string("run", in: value), file: try string("file", in: value), bytes: bytes,
                             width: width, height: height, screen: value["screen"]?.stringValue)
    }

    private static func encode(_ ref: AttachmentRef) -> JSONValue {
        .object([.init(key: "name", value: .string(ref.name)), .init(key: "kind", value: .string(ref.kind.rawValue)),
                 .init(key: "bytes", value: .int(ref.bytes))])
    }

    private static func objectMembers(of value: JSONValue) -> [JSONValue.Member] {
        if case .object(let members) = value { members } else { [] }
    }

    private static func decodeAttachment(_ value: JSONValue) throws -> AttachmentRef {
        guard let kind = AssetKind(rawValue: try string("kind", in: value)),
              let bytes = value["bytes"]?.intValue else { throw AgentThreadError.corrupt("bad attachment") }
        return AttachmentRef(name: try string("name", in: value), kind: kind, bytes: bytes)
    }

    private static func hashesValue(_ hashes: [String: String]) -> JSONValue {
        .object(hashes.sorted { $0.key < $1.key }.map { .init(key: $0.key, value: .string($0.value)) })
    }

    /// Summaries hold no opaque blocks, so their Codable form is safe; it is spliced in as `JSONValue`.
    private static func requestsValue(_ requests: [AgentRequestSummary]) throws -> JSONValue {
        try codableValue(requests)
    }

    private static func codableValue<T: Encodable>(_ value: T) throws -> JSONValue {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return try JSONValue.parse(try encoder.encode(value), maxBytes: maxBytes)
    }

    // MARK: Decode

    public static func decode(_ data: Data) throws -> AgentThread {
        let root: JSONValue
        do { root = try JSONValue.parse(data, maxBytes: maxBytes) } catch {
            throw AgentThreadError.corrupt("not valid JSON: \(error)")
        }
        guard case .object = root else { throw AgentThreadError.corrupt("top level is not an object") }
        let schema = try int("schema", in: root)
        guard schema == AgentThread.currentSchema else { throw AgentThreadError.unsupportedSchema(schema) }
        let nextSnapshot = try int("nextSnapshot", in: root)
        guard nextSnapshot >= 0 else { throw AgentThreadError.corrupt("negative snapshot counter") }
        let messages = try array("messages", in: root).map(decodeMessage)
        try validateStructure(messages)
        var thread = AgentThread(
            schema: schema, model: try string("model", in: root), provider: try decodeProvider(root["provider"]),
            messages: messages,
            requests: try decodeRequests(root["requests"]),
            baselineHashes: try decodeHashes(root["baselineHashes"]),
            contextTokens: try int("contextTokens", in: root), nextSnapshot: nextSnapshot,
            pendingRequest: try decodePending(root["pendingRequest"]),
            prefix: try decodePrefix(root["prefix"]),
            dropsMismatchedThinking: root["dropMismatchedThinking"] == .bool(true),
            openRequest: try decodeOpen(root["openRequest"]),
            failedRequest: try decodeFailed(root["failedRequest"]))
        thread.buildSettings = try decodeBuildSettings(root["buildSettings"])
        return thread
    }

    /// A thread the API would reject is refused at load: it starts with a user message, roles alternate, and every
    /// `tool_use` is answered by `tool_result`s in the next message, which answer nothing else. The one exception
    /// is a final assistant message, whose calls may still be waiting for an answer (a request paused on a question).
    private static func validateStructure(_ messages: [AgentMessage]) throws {
        func ids(_ message: AgentMessage?, uses: Bool) -> Set<String> {
            Set((message?.content ?? []).compactMap { block -> String? in
                switch block {
                case .toolUse(let id, _, _, _) where uses: id
                case .toolResult(let id, _, _, _, _) where !uses: id
                default: nil
                }
            })
        }
        for (index, message) in messages.enumerated() {
            guard message.role == (index.isMultiple(of: 2) ? .user : .assistant) else {
                throw AgentThreadError.invalidStructure("message \(index) breaks user/assistant alternation")
            }
            let previous = index > 0 ? messages[index - 1] : nil
            guard ids(message, uses: false).isSubset(of: ids(previous, uses: true)) else {
                throw AgentThreadError.invalidStructure("message \(index) answers a tool call that was never made")
            }
            let uses = ids(message, uses: true)
            let isOpenTail = index == messages.count - 1 && message.role == .assistant
            guard uses.isEmpty || isOpenTail || ids(index + 1 < messages.count ? messages[index + 1] : nil, uses: false).isSuperset(of: uses) else {
                throw AgentThreadError.invalidStructure("message \(index) has tool calls without results")
            }
        }
    }

    private static func decodeMessage(_ value: JSONValue) throws -> AgentMessage {
        guard let role = AgentMessage.Role(rawValue: try string("role", in: value)) else {
            throw AgentThreadError.corrupt("unknown role")
        }
        return AgentMessage(role: role, content: try array("content", in: value).map(decodeBlock))
    }

    private static func decodeBlock(_ value: JSONValue) throws -> ContentBlock {
        switch try string("type", in: value) {
        case "text":
            return .text(try string("text", in: value))
        case "tool_use":
            return .toolUse(id: try string("id", in: value), name: try string("name", in: value),
                            input: value["input"], rawInput: try string("raw_input", in: value))
        case "tool_result":
            guard case .bool(let isError)? = value["is_error"] else { throw AgentThreadError.corrupt("missing is_error") }
            let attachment: AttachmentRef?
            switch value["attachment"] {
            case nil, .null?: attachment = nil
            case let ref?: attachment = try decodeAttachment(ref)
            }
            var screenshots: [ScreenshotRef] = []
            switch value["screenshot"] {
            case nil, .null?: break
            case let ref?: screenshots.append(try decodeScreenshot(ref))
            }
            switch value["screenshots"] {
            case nil, .null?: break
            case .array(let refs)?: screenshots += try refs.map(decodeScreenshot)
            case _?: throw AgentThreadError.corrupt("bad screenshots")
            }
            return .toolResult(toolUseID: try string("tool_use_id", in: value), text: try string("text", in: value),
                               isError: isError, attachment: attachment, screenshots: screenshots)
        case "attachment":
            return .attachment(try decodeAttachment(value))
        case "opaque":
            guard let inner = value["value"] else { throw AgentThreadError.corrupt("missing opaque value") }
            return .opaque(inner)
        case let other:
            throw AgentThreadError.corrupt("unknown block type \(other)")
        }
    }

    private static func decodeHashes(_ value: JSONValue?) throws -> [String: String]? {
        switch value {
        case nil, .null?: return nil
        case .object(let members)?:
            var hashes: [String: String] = [:]
            for member in members {
                guard let hash = member.value.stringValue else { throw AgentThreadError.corrupt("bad baseline hash") }
                guard hashes.updateValue(hash, forKey: member.key) == nil else {
                    throw AgentThreadError.corrupt("duplicate baseline entry \(member.key)")
                }
            }
            return hashes
        default: throw AgentThreadError.corrupt("baselineHashes is not an object")
        }
    }

    private static func decodeBuildSettings(_ value: JSONValue?) throws -> BuildSettings? {
        switch value {
        case nil, .null?: return nil
        case let value?:
            do { return try JSONDecoder().decode(BuildSettings.self, from: Data(value.serialized().utf8)) } catch {
                throw AgentThreadError.corrupt("bad build settings: \(error)")
            }
        }
    }

    private static func decodeOpen(_ value: JSONValue?) throws -> AgentOpenRequest? {
        switch value {
        case nil, .null?: return nil
        case let value?:
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            do { return try decoder.decode(AgentOpenRequest.self, from: Data(value.serialized().utf8)) } catch {
                throw AgentThreadError.corrupt("bad open request: \(error)")
            }
        }
    }

    private static func decodeFailed(_ value: JSONValue?) throws -> AgentFailedRequest? {
        switch value {
        case nil, .null?: return nil
        case let value?:
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            do { return try decoder.decode(AgentFailedRequest.self, from: Data(value.serialized().utf8)) } catch {
                throw AgentThreadError.corrupt("bad failed request: \(error)")
            }
        }
    }

    private static func decodePending(_ value: JSONValue?) throws -> AgentPendingRequest? {
        switch value {
        case nil, .null?: return nil
        case let value?:
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            do { return try decoder.decode(AgentPendingRequest.self, from: Data(value.serialized().utf8)) } catch {
                throw AgentThreadError.corrupt("bad pending request: \(error)")
            }
        }
    }

    private static func decodeRequests(_ value: JSONValue?) throws -> [AgentRequestSummary] {
        guard case .array? = value else { throw AgentThreadError.corrupt("requests is not an array") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        do { return try decoder.decode([AgentRequestSummary].self, from: Data(value!.serialized().utf8)) } catch {
            throw AgentThreadError.corrupt("bad request summary: \(error)")
        }
    }

    // MARK: Field access

    private static func decodeProvider(_ value: JSONValue?) throws -> ModelProvider {
        guard let value, value != .null else { return .anthropic }
        guard let raw = value.stringValue, let provider = ModelProvider(rawValue: raw) else {
            throw AgentThreadError.corrupt("unknown provider")
        }
        return provider
    }

    private static func string(_ key: String, in value: JSONValue) throws -> String {
        guard let s = value[key]?.stringValue else { throw AgentThreadError.corrupt("missing string \(key)") }
        return s
    }

    private static func int(_ key: String, in value: JSONValue) throws -> Int {
        guard let i = value[key]?.intValue else { throw AgentThreadError.corrupt("missing integer \(key)") }
        return i
    }

    private static func array(_ key: String, in value: JSONValue) throws -> [JSONValue] {
        guard case .array(let items)? = value[key] else { throw AgentThreadError.corrupt("missing array \(key)") }
        return items
    }
}
