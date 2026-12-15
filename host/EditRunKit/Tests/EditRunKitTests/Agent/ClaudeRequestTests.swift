import Testing
import Foundation
@testable import EditRunKit

let sentinelKey = "sk-ant-TEST-SENTINEL"

private let schema: JSONValue = .object([
    "type": .string("object"),
    "properties": .object(["name": .object(["type": .string("string")])]),
    "required": .array([.string("name")]),
    "additionalProperties": .bool(false),
])

private func tools() -> [ToolSpec] {
    [ToolSpec(name: "read_file", description: "Read", inputSchema: schema),
     ToolSpec(name: "build", description: "Build", inputSchema: .object(["type": .string("object")]))]
}

private func userMsg(_ t: String) -> AgentMessage { AgentMessage(role: .user, content: [.text(t)]) }

private func body(_ messages: [AgentMessage] = [userMsg("hi")], tools: [ToolSpec] = tools(),
                  model: AgentModel = .opus) throws -> JSONValue {
    let req = try ClaudeRequest.make(apiKey: sentinelKey, model: model, system: "SYS", messages: messages, tools: tools)
    let data = try #require(req.httpBody)
    return try JSONValue.parse(data)
}

@Suite struct ClaudeRequestTests {
    @Test func theModelIDGoesOutUnchanged() throws {
        for id in ["claude-opus-5-5", "claude-sonnet-5-5-20261101", "claude-future-model"] {
            let b = try body(model: ModelMetadataTable.resolve(provider: .anthropic, id: id))
            #expect(b["model"] == .string(id))
        }
    }

    @Test func bodyCarriesTheRequiredSettings() throws {
        let b = try body(model: .sonnet)
        #expect(b["model"] == .string("claude-sonnet-5-5"))
        #expect(b["max_tokens"] == .int(64000))
        #expect(b["stream"] == .bool(true))
        #expect(b["thinking"]?.serialized() == #"{"type":"adaptive","display":"summarized"}"#)
        #expect(b["output_config"]?.serialized() == #"{"effort":"high"}"#)
        #expect(b["tool_choice"]?.serialized() == #"{"type":"auto"}"#)
        #expect(b["fallbacks"] == .string("default"))
    }

    @Test func bodyOmitsSamplingAndBudgetParameters() throws {
        let req = try ClaudeRequest.make(
            apiKey: sentinelKey, model: .opus, system: "s", messages: [userMsg("x")], tools: tools())
        let data = try #require(req.httpBody)
        let text = String(decoding: data, as: UTF8.self)
        for forbidden in ["temperature", "budget_tokens", "top_p", "top_k"] {
            #expect(!text.contains(forbidden))
        }
    }

    @Test func systemIsOneCachedTextBlock() throws {
        let b = try body()
        #expect(b["system"]?.serialized(sortedKeys: true)
                == #"[{"cache_control":{"type":"ephemeral"},"text":"SYS","type":"text"}]"#)
    }

    @Test func everyToolIsEagerWithClosedSchemaAndStrictFollowsPolicy() throws {
        let specs = [ToolSpec(name: "write_file", description: "Write", inputSchema: schema),
                     ToolSpec(name: "build", description: "Build", inputSchema: .object(["type": .string("object")]))]
        guard case .array(let encoded)? = try body(tools: specs)["tools"] else { Issue.record("no tools"); return }
        #expect(encoded.count == 2)
        for tool in encoded {
            #expect(tool["eager_input_streaming"] == .bool(true))
            #expect(tool["input_schema"]?["additionalProperties"] == .bool(false))
            #expect(tool["input_schema"]?["required"] != nil)
        }
        #expect(encoded[0]["strict"] == .bool(true))
        #expect(encoded[1]["strict"] == nil)
        #expect(encoded[1]["input_schema"]?["required"] == .array([]))
    }

    private func strictCount(_ specs: [ToolSpec]) throws -> Int {
        guard case .array(let encoded)? = try body(tools: specs)["tools"] else { return -1 }
        return encoded.filter { $0["strict"] == .bool(true) }.count
    }

    @Test func aFreshThreadsRequestStaysUnderTheStrictToolLimit() throws {
        let count = try strictCount(AgentTools.specs(webSearch: true))
        #expect(count <= ClaudeRequest.maxStrictTools)
        #expect(count > 0)
    }

    @Test func aThreadFrozenWithTwentyTwoStrictToolsStaysUnderTheLimit() throws {
        // The s30 shape: 22 tools saved in the thread's frozen prefix, round-tripped through the thread file.
        let s30 = AgentTools.specs(webSearch: true).filter { $0.name != AgentTools.editFileName && $0.name != AgentTools.setBuildSettingName }
        #expect(s30.count == 22)
        let saved = try AgentThreadCodec.encode(AgentThread(model: "m", prefix: AgentPrefix(system: "S", tools: s30)))
        let frozen = try #require(try AgentThreadCodec.decode(saved).prefix).tools
        #expect(frozen == s30)
        #expect(try strictCount(frozen) <= ClaudeRequest.maxStrictTools)
    }

    @Test func theCapBacksUpThePolicyForToolsItDoesNotKnow() throws {
        let many = (0..<30).map { ToolSpec(name: "t\($0)", description: "", inputSchema: schema) }
        #expect(try strictCount(many) <= ClaudeRequest.maxStrictTools)
    }

    @Test func theReviewersToolsAreReadOnlyAndItsReportToolIsStrict() throws {
        let specs = ReviewTools.specs
        #expect(Set(specs.map(\.name)) == ["list_files", "read_file", "grep_files", "report_findings"])
        guard case .array(let encoded)? = try body(tools: specs)["tools"] else { Issue.record("no tools"); return }
        let report = try #require(encoded.first { $0["name"] == .string("report_findings") })
        #expect(report["strict"] == .bool(true))
        #expect(try strictCount(specs) <= ClaudeRequest.maxStrictTools)
        // The agent's own tool list never offers the report tool, and keeps its strict headroom.
        #expect(!AgentTools.specs(webSearch: true).contains { $0.name == "report_findings" })
        #expect(AgentTools.strictToolNames.count <= ClaudeRequest.maxStrictTools - 2)
    }

    /// The strict tools' schemas as encoded for the wire, summed.
    private func strictBudget(_ specs: [ToolSpec]) throws -> StrictSchemaBudget {
        guard case .array(let encoded)? = try body(tools: specs)["tools"] else { return StrictSchemaBudget() }
        return encoded.filter { $0["strict"] == .bool(true) }
            .reduce(StrictSchemaBudget()) { $0 + StrictSchemaBudget(schema: $1["input_schema"] ?? .null) }
    }

    @Test func theEncodedStrictSchemasStayInsideTheOptionalAndUnionBudgets() throws {
        // The API allows at most 24 optional and 16 union-typed parameters across a request's strict schemas
        // (nested objects and array items included): the same class of outage as s31's 20-tool limit.
        for specs in [AgentTools.specs(webSearch: true), AgentTools.specs(webSearch: false), ReviewTools.specs] {
            let budget = try strictBudget(specs)
            #expect(budget.optional <= StrictSchemaBudget.maxOptional, "optional: \(budget.optional)")
            #expect(budget.union <= StrictSchemaBudget.maxUnion, "union: \(budget.union)")
        }
    }

    @Test func budgetCountsNestedObjectsAndArrayItemsAndUnions() {
        let schema = try! JSONValue.parse("""
        {"type":"object","required":["a"],"properties":{
          "a":{"type":"string"},
          "b":{"type":["string","null"]},
          "c":{"anyOf":[{"type":"string"},{"type":"integer"}]},
          "d":{"type":"array","items":{"type":"object","required":["x"],"properties":{"x":{"type":"string"},"y":{"type":"boolean"}}}},
          "e":{"type":"object","properties":{"z":{"type":"string"}}}}}
        """)
        #expect(StrictSchemaBudget(schema: schema) == StrictSchemaBudget(optional: 6, union: 2))
    }

    @Test func overBudgetStrictToolsAreDemotedLowestPriorityFirst() throws {
        // Three tools each with 10 optional parameters: 30 > 24, so the lowest-priority one goes non-strict.
        func tool(_ name: String) -> ToolSpec {
            let props = (0..<10).map { JSONValue.Member(key: "p\($0)", value: .object(["type": .string("string")])) }
            return ToolSpec(name: name, description: "", inputSchema: .object(["type": .string("object"), "properties": .object(props)]))
        }
        let specs = [tool("grep_files"), tool("write_file"), tool("run")]
        guard case .array(let encoded)? = try body(tools: specs)["tools"] else { Issue.record("no tools"); return }
        let strict = Dictionary(uniqueKeysWithValues: encoded.map { ($0["name"]?.stringValue ?? "", $0["strict"] == .bool(true)) })
        #expect(strict == ["write_file": true, "run": true, "grep_files": false])
        #expect(try strictBudget(specs).optional <= StrictSchemaBudget.maxOptional)
    }

    @Test func overBudgetUnionsAreDemotedToo() throws {
        func tool(_ name: String) -> ToolSpec {
            let props = (0..<9).map { JSONValue.Member(key: "p\($0)", value: .object(["type": .array([.string("string"), .string("null")])])) }
            return ToolSpec(name: name, description: "",
                            inputSchema: .object(["type": .string("object"), "properties": .object(props),
                                                  "required": .array((0..<9).map { .string("p\($0)") })]))
        }
        let specs = [tool("write_file"), tool("run")]  // 18 unions > 16
        let budget = try strictBudget(specs)
        #expect(budget.union <= StrictSchemaBudget.maxUnion)
        #expect(budget.union == 9, "one tool stays strict")
    }

    @Test func theStrictPolicyLeavesHeadroomUnderTheLimit() {
        #expect(AgentTools.strictToolNames.count <= ClaudeRequest.maxStrictTools - 2)
    }

    @Test func onlyTheLastToolHasCacheControl() throws {
        guard case .array(let encoded)? = try body()["tools"] else { Issue.record("no tools"); return }
        #expect(encoded[0]["cache_control"] == nil)
        #expect(encoded[1]["cache_control"]?.serialized() == #"{"type":"ephemeral"}"#)
    }

    @Test func goldenMessageMapping() throws {
        let thinking = try JSONValue.parse(#"{"type":"thinking","thinking":"hm","signature":"sig=="}"#)
        let messages = [
            userMsg("make it"),
            AgentMessage(role: .assistant, content: [
                .opaque(thinking),
                .text("ok"),
                .toolUse(id: "t1", name: "read_file", input: try JSONValue.parse(#"{"name":"A.swift"}"#), rawInput: ""),
                .toolUse(id: "t2", name: "build", input: nil, rawInput: "{bad"),
            ]),
            AgentMessage(role: .user, content: [
                .toolResult(toolUseID: "t1", text: "contents", isError: false),
                .toolResult(toolUseID: "t2", text: "boom", isError: true),
            ]),
        ]
        let encoded = try #require(body(messages)["messages"])
        #expect(encoded.serialized(sortedKeys: true) == """
        [{"content":[{"text":"make it","type":"text"}],"role":"user"},\
        {"content":[{"signature":"sig==","thinking":"hm","type":"thinking"},\
        {"text":"ok","type":"text"},\
        {"id":"t1","input":{"name":"A.swift"},"name":"read_file","type":"tool_use"},\
        {"id":"t2","input":{},"name":"build","type":"tool_use"}],"role":"assistant"},\
        {"content":[{"content":"contents","is_error":false,"tool_use_id":"t1","type":"tool_result"},\
        {"cache_control":{"type":"ephemeral"},"content":"boom","is_error":true,"tool_use_id":"t2","type":"tool_result"}],"role":"user"}]
        """)
    }

    @Test func onlyTheLastBlockOfTheLastMessageCarriesCacheControl() throws {
        let messages = [
            userMsg("make it"),
            AgentMessage(role: .assistant, content: [.text("ok"), .toolUse(id: "t1", name: "build", input: .object([JSONValue.Member]()), rawInput: "{}")]),
            AgentMessage(role: .user, content: [
                .toolResult(toolUseID: "t1", text: "first", isError: false),
                .toolResult(toolUseID: "t2", text: "last", isError: false),
            ]),
        ]
        guard case .array(let encoded)? = try body(messages)["messages"] else { Issue.record("no messages"); return }
        let blocks = encoded.flatMap { message -> [JSONValue] in
            if case .array(let content)? = message["content"] { return content }
            return []
        }
        let marked = blocks.enumerated().filter { $0.element["cache_control"] != nil }
        #expect(marked.map(\.offset) == [blocks.count - 1])
        #expect(marked.first?.element["cache_control"]?.serialized() == #"{"type":"ephemeral"}"#)
        #expect(marked.first?.element["tool_use_id"] == .string("t2"))
    }

    @Test func aSingleUserTextMessageIsCachedToo() throws {
        guard case .array(let encoded)? = try body()["messages"], case .array(let blocks)? = encoded[0]["content"] else {
            Issue.record("shape"); return
        }
        #expect(blocks.map { $0["cache_control"]?.serialized() } == [#"{"type":"ephemeral"}"#])
    }

    @Test func requestUsesThreeOfTheFourCacheBreakpoints() throws {
        let req = try ClaudeRequest.make(apiKey: sentinelKey, model: .opus, system: "SYS", messages: [userMsg("hi")], tools: tools())
        let text = String(decoding: try #require(req.httpBody), as: UTF8.self)
        #expect(text.components(separatedBy: "cache_control").count - 1 == 3)
    }

    @Test func opaqueBlocksAreEmittedVerbatim() throws {
        let raw = #"{"type":"redacted_thinking","data":"AbC\n✓"}"#
        let msgs = [userMsg("x"), AgentMessage(role: .assistant, content: [.opaque(try JSONValue.parse(raw))]),
                    userMsg("y")]
        let encoded = try body(msgs)["messages"]
        guard case .array(let all)? = encoded, case .array(let blocks)? = all[1]["content"] else {
            Issue.record("shape"); return
        }
        #expect(blocks[0].serialized() == (try JSONValue.parse(raw)).serialized())
    }

    @Test func assistantPrefillIsRejected() {
        let msgs = [userMsg("x"), AgentMessage(role: .assistant, content: [.text("pre")])]
        #expect(throws: AgentError.invalidResponse("assistant prefill")) {
            try ClaudeRequest.make(apiKey: sentinelKey, model: .opus, system: "", messages: msgs, tools: [])
        }
    }

    @Test func headers() throws {
        let req = try ClaudeRequest.make(apiKey: sentinelKey, model: .opus, system: "", messages: [userMsg("x")], tools: [])
        #expect(req.httpMethod == "POST")
        #expect(req.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(req.value(forHTTPHeaderField: "x-api-key") == sentinelKey)
        #expect(req.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(req.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
        #expect(req.value(forHTTPHeaderField: "content-type") == "application/json")
    }

    @Test func requestsBypassEveryHTTPCache() throws {
        let message = try ClaudeRequest.make(apiKey: sentinelKey, model: .opus, system: "", messages: [userMsg("x")], tools: [])
        #expect(message.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
    }

    @Test func redactedDescriptionNeverContainsTheKey() throws {
        let req = try ClaudeRequest.make(apiKey: sentinelKey, model: .opus, system: "", messages: [userMsg("x")], tools: [])
        let described = ClaudeRequest.redactedDescription(req)
        #expect(!described.contains(sentinelKey))
        #expect(!described.contains("TEST-SENTINEL"))
        #expect(described.contains("POST"))
        #expect(described.contains("/v1/messages"))
    }

    @Test(arguments: ["", "   ", "sk-ant-bad\nkey", "sk ant", "sk-ant-é"])
    func malformedKeysAreRejectedWithoutEchoingThem(key: String) {
        do {
            _ = try ClaudeRequest.make(apiKey: key, model: .opus, system: "", messages: [userMsg("x")], tools: [])
            Issue.record("expected throw")
        } catch {
            #expect(error as? AgentError == .invalidResponse("malformed API key"))
        }
    }

    @Test func surroundingWhitespaceInTheKeyIsTrimmed() throws {
        let req = try ClaudeRequest.make(apiKey: "  \(sentinelKey)\n", model: .opus, system: "", messages: [userMsg("x")], tools: [])
        #expect(req.value(forHTTPHeaderField: "x-api-key") == sentinelKey)
    }
}

@Suite struct ClaudeRequestImageTests {
    private let image: ContentBlock = .opaque(.object([
        "type": .string("image"),
        "source": .object(["type": .string("base64"), "media_type": .string("image/jpeg"), "data": .string("QUJD")]),
    ]))

    private func firstMessageBlocks(_ content: [ContentBlock]) throws -> [JSONValue] {
        guard case .array(let messages)? = try body([AgentMessage(role: .user, content: content)])["messages"],
              case .array(let blocks)? = messages.first?["content"] else { throw AgentError.invalidResponse("shape") }
        return blocks
    }

    @Test func anImageBlockIsSentVerbatim() throws {
        let blocks = try firstMessageBlocks([image, .text("look")])
        #expect(blocks[0]["type"] == .string("image"))
        #expect(blocks[0]["source"]?["media_type"] == .string("image/jpeg"))
        #expect(blocks[0]["source"]?["data"] == .string("QUJD"))
    }

    @Test func cacheControlLandsOnAnOpaqueLastBlock() throws {
        let blocks = try firstMessageBlocks([.text("look"), image])
        #expect(blocks[0]["cache_control"] == nil)
        #expect(blocks[1]["type"] == .string("image"))
        #expect(blocks[1]["cache_control"]?.serialized() == #"{"type":"ephemeral"}"#)
    }
}

