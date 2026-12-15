import Testing
import Foundation
@testable import EditRunKit

private let keys: [ModelProvider: String] = [
    .anthropic: "sk-ant-A", .openai: "sk-proj-O", .deepseek: "sk-D", .openrouter: "sk-or-R", .custom: "sk-C",
]
private let local = CustomEndpointConfig(name: "Mac Studio", baseURL: URL(string: "http://studio.local:11434/v1")!,
                                         format: .openAIChat, modelID: "llama3.1:8b")

private func send(_ model: AgentModel, keys: [ModelProvider: String] = keys,
                  custom: CustomEndpointConfig? = local) async throws -> URLRequest {
    let transport = FakeTransport([FakeTransport.status(400, body: "stop")])
    let backend = try AgentBackendFactory.make(model: model, keys: { keys[$0] }, custom: custom, transport: transport)
    _ = try? await backend.turn(system: "s", messages: [AgentMessage(role: .user, content: [.text("hi")])], tools: [],
                                onDelta: { _ in })
    return try #require(transport.requests.first)
}

private func model(_ provider: ModelProvider, _ id: String) -> AgentModel {
    ModelMetadataTable.resolve(provider: provider, id: id)
}

/// Every header value a request carries, to check no other provider's key rides along.
private func headerValues(_ request: URLRequest) -> String {
    (request.allHTTPHeaderFields ?? [:]).values.joined(separator: " ")
}

@Suite struct AgentBackendFactoryTests {
    @Test(arguments: [
        (ModelProvider.anthropic, "claude-opus-5-5", "https://api.anthropic.com/v1/messages", "sk-ant-A"),
        (.deepseek, "deepseek-v4-pro", "https://api.deepseek.com/anthropic/v1/messages", "sk-D"),
        (.openai, "gpt-5.5", "https://api.openai.com/v1/chat/completions", "sk-proj-O"),
        (.openrouter, "openai/gpt-5.5", "https://openrouter.ai/api/v1/chat/completions", "sk-or-R"),
        (.custom, "llama3.1:8b", "http://studio.local:11434/v1/chat/completions", "sk-C"),
    ])
    func eachProviderGoesToItsOwnHostWithOnlyItsOwnKey(provider: ModelProvider, id: String, url: String, key: String) async throws {
        let request = try await send(model(provider, id))
        #expect(request.url?.absoluteString == url)
        let headers = headerValues(request)
        #expect(headers.contains(key))
        for other in keys.values where other != key { #expect(!headers.contains(other), "\(other) sent to \(url)") }
    }

    @Test func aClaudeFormatCustomEndpointUsesTheMessagesPath() async throws {
        var claudeFormat = local
        claudeFormat.format = .claudeMessages
        claudeFormat.baseURL = URL(string: "https://litellm.example.com")!
        let request = try await send(model(.custom, "llama3.1:8b"), custom: claudeFormat)
        #expect(request.url?.absoluteString == "https://litellm.example.com/v1/messages")
        #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-C")
    }

    @Test(arguments: [ModelProvider.anthropic, .openai, .deepseek, .openrouter])
    func aProviderWithoutAKeyIsMissingKey(provider: ModelProvider) {
        #expect(throws: AgentBackendFactory.Failure.missingKey(provider)) {
            try AgentBackendFactory.make(model: model(provider, "m"), keys: { _ in nil }, custom: local, transport: FakeTransport([]))
        }
    }

    @Test func aCustomEndpointWithoutAKeySendsNone() async throws {
        let request = try await send(model(.custom, "llama3.1:8b"), keys: [:])
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func aCustomModelWithoutAConfiguredEndpointFails() {
        #expect(throws: AgentBackendFactory.Failure.noCustomEndpoint) {
            try AgentBackendFactory.make(model: model(.custom, "x"), keys: { keys[$0] }, custom: nil, transport: FakeTransport([]))
        }
    }

    @Test func aStoredEndpointThatNoLongerValidatesIsRefused() {
        var remote = local
        remote.baseURL = URL(string: "http://evil.com/v1")!
        #expect(throws: AgentBackendFactory.Failure.invalidEndpoint) {
            try AgentBackendFactory.make(model: model(.custom, "x"), keys: { keys[$0] }, custom: remote, transport: FakeTransport([]))
        }
    }
}

@Suite struct CustomEndpointConfigTests {
    @Test func itRoundTripsThroughItsStoredForm() throws {
        var config = local
        config.contextWindow = 32_000
        config.inputPerMTok = 0.5
        config.outputPerMTok = 1.5
        config.supportsImages = true
        #expect(CustomEndpointConfig.decode(config.encoded()) == config)
    }

    @Test func itDefaultsToA128kWindowNoPricesAndNoImages() {
        let model = local.model
        #expect(model.provider == .custom)
        #expect(model.id == "llama3.1:8b")
        #expect(model.contextWindow == 128_000)
        #expect(model.prices == nil)
        #expect(!model.supportsImages)
    }

    @Test func pricesNeedBothInputAndOutput() {
        var config = local
        config.inputPerMTok = 1
        #expect(config.model.prices == nil)
        config.outputPerMTok = 2
        #expect(config.model.prices == ModelPrices(inputPerMTok: 1, outputPerMTok: 2))
    }

    @Test func aStoredFormWhoseURLNoLongerValidatesIsDropped() throws {
        var remote = local
        remote.baseURL = URL(string: "http://evil.com/v1")!
        #expect(CustomEndpointConfig.decode(remote.encoded()) == nil)
        #expect(CustomEndpointConfig.decode(Data("garbage".utf8)) == nil)
    }
}
