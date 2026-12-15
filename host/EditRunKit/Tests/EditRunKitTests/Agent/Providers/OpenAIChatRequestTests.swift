import Testing
import Foundation
@testable import EditRunKit

private let gpt = ModelMetadataTable.resolve(provider: .openai, id: "gpt-5.5")
private let textOnly = AgentModel(provider: .custom, id: "llama3", displayName: "llama3", contextWindow: 128_000,
                                  prices: nil, supportsImages: false, isReasoning: false)

/// The image block the expanders emit (Anthropic-shaped), shared with them so the encoder keeps reading their output.
let expandedImage: JSONValue = .object([
    "type": .string("image"),
    "source": .object(["type": .string("base64"), "media_type": .string("image/jpeg"), "data": .string("SU1H")]),
])

private func call(_ id: String, _ name: String, _ input: JSONValue?) -> ContentBlock {
    .toolUse(id: id, name: name, input: input, rawInput: input?.serialized() ?? "{\"na")
}

private func make(_ messages: [AgentMessage], model: AgentModel = gpt, endpoint: OpenAIEndpoint = .openAI,
                  key: String = "sk-oa", tools: [ToolSpec] = []) throws -> (URLRequest, JSONValue) {
    let request = try OpenAIChatRequest.make(endpoint: endpoint, apiKey: key, model: model, system: "SYS",
                                             messages: messages, tools: tools)
    return (request, try JSONValue.parse(try #require(request.httpBody)))
}

private func messages(_ body: JSONValue) -> [JSONValue] {
    guard case .array(let items)? = body["messages"] else { return [] }
    return items
}

@Suite struct OpenAIChatRequestTests {
    @Test func theBodyStreamsWithUsageAndStartsWithTheSystemPrompt() throws {
        let (request, body) = try make([AgentMessage(role: .user, content: [.text("hi")])])
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(request.httpMethod == "POST")
        #expect(body["model"] == .string("gpt-5.5"))
        #expect(body["stream"] == .bool(true))
        #expect(body["stream_options"]?.serialized() == #"{"include_usage":true}"#)
        #expect(body["max_tokens"] == nil && body["max_completion_tokens"] == nil)
        #expect(messages(body).first?.serialized(sortedKeys: true) == #"{"content":"SYS","role":"system"}"#)
        #expect(messages(body).last?.serialized(sortedKeys: true) == #"{"content":"hi","role":"user"}"#)
    }

    @Test func parallelToolCallsAndTheirResultsRoundTrip() throws {
        let thread = [
            AgentMessage(role: .user, content: [.text("go")]),
            AgentMessage(role: .assistant, content: [
                .opaque(.object(["type": .string("thinking"), "thinking": .string("secret"), "signature": .string("s")])),
                .text("Reading both."),
                call("c1", "read_file", .object(["name": .string("A.swift")])),
                call("c2", "read_file", .object(["name": .string("B.swift")])),
            ]),
            AgentMessage(role: .user, content: [
                .toolResult(toolUseID: "c1", text: "a", isError: false),
                .toolResult(toolUseID: "c2", text: "no such file", isError: true),
            ]),
        ]
        let (_, body) = try make(thread)
        let sent = messages(body)
        #expect(sent.count == 5)
        #expect(sent[2]["role"] == .string("assistant"))
        #expect(sent[2]["content"] == .string("Reading both."))
        #expect(sent[2]["tool_calls"]?.serialized(sortedKeys: true) == #"[{"function":{"arguments":"{\"name\":\"A.swift\"}","name":"read_file"},"id":"c1","type":"function"},{"function":{"arguments":"{\"name\":\"B.swift\"}","name":"read_file"},"id":"c2","type":"function"}]"#)
        #expect(sent[3].serialized(sortedKeys: true) == #"{"content":"a","role":"tool","tool_call_id":"c1"}"#)
        #expect(sent[4].serialized(sortedKeys: true) == #"{"content":"Error: no such file","role":"tool","tool_call_id":"c2"}"#)
        #expect(!body.serialized().contains("secret"), "thinking is never replayed")
    }

    @Test func aCutOffCallIsSentWithEmptyArguments() throws {
        let thread = [AgentMessage(role: .user, content: [.text("go")]),
                      AgentMessage(role: .assistant, content: [call("c1", "write_file", nil)]),
                      AgentMessage(role: .user, content: [.toolResult(toolUseID: "c1", text: "cut off", isError: true)])]
        let (_, body) = try make(thread)
        #expect(messages(body)[2]["content"] == .null)
        #expect(messages(body)[2]["tool_calls"]?.serialized().contains(#""arguments":"{}""#) == true)
    }

    @Test func aScreenshotMovesIntoAUserMessageAfterTheToolMessages() throws {
        let screenshotResult: JSONValue = .object([
            "type": .string("tool_result"), "tool_use_id": .string("r1"),
            "content": .array([.object(["type": .string("text"), "text": .string("Ran for 3 s.")]),
                               .object(["type": .string("text"), "text": .string("Home screen")]), expandedImage]),
            "is_error": .bool(false),
        ])
        let thread = [AgentMessage(role: .user, content: [.text("go")]),
                      AgentMessage(role: .assistant, content: [call("r1", "run", .object([:])), call("l1", "list_files", .object([:]))]),
                      AgentMessage(role: .user, content: [.opaque(screenshotResult), .toolResult(toolUseID: "l1", text: "A.swift", isError: false),
                                                          .text("The user added this.")])]
        let (_, body) = try make(thread)
        let sent = messages(body)
        #expect(sent.count == 6)
        #expect(sent[3].serialized(sortedKeys: true) == #"{"content":"Ran for 3 s.\nHome screen","role":"tool","tool_call_id":"r1"}"#)
        #expect(sent[4]["role"] == .string("tool"))
        #expect(sent[5]["role"] == .string("user"))
        guard case .array(let parts)? = sent[5]["content"] else { Issue.record("expected parts"); return }
        #expect(parts.contains { $0["image_url"]?["url"]?.stringValue == "data:image/jpeg;base64,SU1H" })
        #expect(parts.contains { $0["text"]?.stringValue == "The user added this." })
        #expect(!sent[3].serialized().contains("image"), "a tool message carries text only")
    }

    /// Guards the coupling: the encoder reads the expanders' real output, not only a hand-written copy of it.
    @Test func theScreenshotExpandersOutputReachesTheModelAsAnImage() throws {
        struct OneShot: ScreenshotStore { func read(_ ref: ScreenshotRef) -> Data? { Data("JPG".utf8) } }
        let ref = ScreenshotRef(run: "app-run-1", file: "x/shot.jpg", bytes: 3, width: 1, height: 1, screen: "Screen")
        let thread = ScreenshotExpander(store: OneShot()).expand([
            AgentMessage(role: .user, content: [.text("go")]),
            AgentMessage(role: .assistant, content: [call("r1", "run", .object([:]))]),
            AgentMessage(role: .user, content: [.toolResult(toolUseID: "r1", text: "Ran.", isError: false, screenshots: [ref])]),
        ])
        let (_, body) = try make(thread)
        let sent = messages(body)
        #expect(sent[3]["content"] == .string("Ran.\nScreen"))
        guard case .array(let parts)? = sent.last?["content"] else { Issue.record("expected parts"); return }
        #expect(parts.contains { $0["image_url"]?["url"]?.stringValue == "data:image/jpeg;base64,\(Data("JPG".utf8).base64EncodedString())" })
    }

    @Test func anAttachedImageInAUserMessageBecomesAnImageURLPart() throws {
        let (_, body) = try make([AgentMessage(role: .user, content: [.opaque(expandedImage), .text("like this")])])
        guard case .array(let parts)? = messages(body).last?["content"] else { Issue.record("expected parts"); return }
        #expect(parts.first?.serialized(sortedKeys: true) == #"{"image_url":{"url":"data:image/jpeg;base64,SU1H"},"type":"image_url"}"#)
        #expect(parts.last?.serialized(sortedKeys: true) == #"{"text":"like this","type":"text"}"#)
    }

    @Test func aModelWithoutImagesGetsATextNoteInstead() throws {
        let (_, body) = try make([AgentMessage(role: .user, content: [.opaque(expandedImage), .text("like this")])], model: textOnly)
        let text = body.serialized()
        #expect(!text.contains("image_url"))
        #expect(messages(body).last?["content"]?.stringValue?.contains(OpenAIChatRequest.noImageNote) == true)
    }

    @Test func toolsAreFunctionsWithoutStrict() throws {
        let (_, body) = try make([AgentMessage(role: .user, content: [.text("hi")])], tools: AgentTools.specs(webSearch: true))
        guard case .array(let tools)? = body["tools"] else { Issue.record("no tools"); return }
        #expect(tools.count == AgentTools.specs(webSearch: true).count)
        #expect(tools.first?["type"] == .string("function"))
        #expect(tools.first?["function"]?["name"] == .string(AgentTools.specs(webSearch: true)[0].name))
        #expect(tools.first?["function"]?["parameters"] != nil)
        #expect(!body.serialized().contains("\"strict\""))
    }

    @Test func reasoningModelsGetHighEffortInTheirProvidersParameter() throws {
        let (_, openAI) = try make([AgentMessage(role: .user, content: [.text("hi")])])
        #expect(openAI["reasoning_effort"] == .string("high"))
        let router = AgentModel(provider: .openrouter, id: "openai/gpt-5.5", displayName: "GPT", contextWindow: 1,
                                prices: nil, supportsImages: true, isReasoning: true)
        let (_, viaRouter) = try make([AgentMessage(role: .user, content: [.text("hi")])], model: router, endpoint: .openRouter)
        #expect(viaRouter["reasoning"]?.serialized() == #"{"effort":"high"}"#)
        #expect(viaRouter["reasoning_effort"] == nil)
        let (_, plain) = try make([AgentMessage(role: .user, content: [.text("hi")])], model: textOnly)
        #expect(plain["reasoning_effort"] == nil && plain["reasoning"] == nil)
    }

    @Test func theKeyIsABearerTokenAndAbsentWhenEmpty() throws {
        let (keyed, _) = try make([AgentMessage(role: .user, content: [.text("hi")])])
        #expect(keyed.value(forHTTPHeaderField: "Authorization") == "Bearer sk-oa")
        let local = OpenAIEndpoint.custom(URL(string: "http://localhost:11434/v1")!)
        let (keyless, _) = try make([AgentMessage(role: .user, content: [.text("hi")])], model: textOnly, endpoint: local, key: "")
        #expect(keyless.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(keyless.url?.absoluteString == "http://localhost:11434/v1/chat/completions")
    }

    @Test func aMalformedKeyIsRefused() {
        #expect(throws: AgentError.self) { try make([AgentMessage(role: .user, content: [.text("hi")])], key: "bad key\n") }
    }
}
