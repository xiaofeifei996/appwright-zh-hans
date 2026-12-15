import Testing
import Foundation
@testable import EditRunKit

private let gpt = ModelMetadataTable.resolve(provider: .openai, id: "gpt-5.5")
private let openAIKey = "sk-proj-OPENAI-SENTINEL"

private func backend(_ replies: [FakeTransport.Reply], endpoint: OpenAIEndpoint = .openAI,
                     key: String = openAIKey) -> (OpenAIChatBackend, FakeTransport) {
    let transport = FakeTransport(replies)
    return (OpenAIChatBackend(apiKey: key, model: gpt, endpoint: endpoint, transport: transport), transport)
}

private func call(_ backend: any AgentBackend, onDelta: @escaping @Sendable (AgentDelta) -> Void = { _ in }) async throws -> AgentTurn {
    try await backend.turn(system: "s", messages: [AgentMessage(role: .user, content: [.text("hi")])],
                           tools: AgentTools.specs, onDelta: onDelta)
}

@Suite struct OpenAIChatBackendTests {
    @Test func aKeyStraddlingTheErrorBodyCutIsStillRedacted() async {
        let body = String(repeating: "x", count: BackendFailures.maxErrorBodyBytes - 5) + openAIKey + " tail"
        let (b, _) = backend([FakeTransport.status(400, body: body)])
        do {
            _ = try await call(b)
            Issue.record("expected an HTTP error")
        } catch AgentError.http(_, let text) {
            #expect(!text.contains(String(openAIKey.prefix(5))), "no part of the key survives the cut")
            #expect(text.utf8.count <= BackendFailures.maxErrorBodyBytes)
        } catch {
            Issue.record("unexpected \(error)")
        }
    }

    @Test func aFullTurnStreamsThroughTheAccumulator() async throws {
        let data = try ProviderFixtures.data("openai-tool-call-split.sse")
        let (b, transport) = backend([FakeTransport.ok(fixture: data)])
        let seen = Box<[AgentDelta]>([])
        let turn = try await call(b) { d in seen.mutate { $0.append(d) } }
        #expect(turn == (try replayOpenAI(data)))
        #expect(seen.value.first == .text("Writing "))
        let request = try #require(transport.requests.first)
        #expect(request.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(openAIKey)")
    }

    @Test(arguments: [401, 403])
    func anAuthFailureIsUnauthorized(status: Int) async {
        let (b, _) = backend([FakeTransport.status(status, body: #"{"error":{"message":"Incorrect API key"}}"#)])
        await #expect(throws: AgentError.unauthorized) { try await call(b) }
    }

    @Test func a429ReadsRetryAfter() async {
        let (b, _) = backend([FakeTransport.status(429, headers: ["retry-after": "9"])])
        await #expect(throws: AgentError.rateLimited(retryAfter: 9)) { try await call(b) }
    }

    @Test(arguments: [502, 503, 529])
    func anUnavailableServerIsOverloaded(status: Int) async {
        let (b, _) = backend([FakeTransport.status(status)])
        await #expect(throws: AgentError.overloaded) { try await call(b) }
    }

    @Test func otherStatusesPassTheBodyThrough() async {
        let (b, _) = backend([FakeTransport.status(400, body: "bad tool schema")])
        await #expect(throws: AgentError.http(status: 400, body: "bad tool schema")) { try await call(b) }
    }

    @Test func errorsNeverContainTheKeyEvenWhenTheServerEchoesIt() async {
        let echo = "Incorrect API key provided: \(openAIKey)"
        for reply in [FakeTransport.status(400, body: echo), FakeTransport.status(500, body: echo)] {
            let (b, _) = backend([reply])
            do { _ = try await call(b); Issue.record("expected a throw") }
            catch { #expect(!String(reflecting: error).contains(openAIKey)) }
        }
        let b = OpenAIChatBackend(apiKey: openAIKey, model: gpt, endpoint: .openAI, transport: FakeTransport([]))
        for text in [String(describing: b), String(reflecting: b), "\(Mirror(reflecting: b).children.map(\.value))"] {
            #expect(!text.contains(openAIKey))
        }
    }

    @Test func aMissingKeyIsUnauthorizedWithoutAnyRequestUnlessTheServerTakesNone() async throws {
        let (b, transport) = backend([], key: "")
        await #expect(throws: AgentError.unauthorized) { try await call(b) }
        #expect(transport.requests.isEmpty)
        let local = OpenAIEndpoint.custom(URL(string: "http://localhost:11434/v1")!)
        let (keyless, localTransport) = backend([FakeTransport.ok(fixture: try ProviderFixtures.data("openai-reasoning-text.sse"))],
                                                endpoint: local, key: "")
        _ = try await call(keyless)
        #expect(localTransport.requests.first?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func retryingBackendRetriesA429() async throws {
        let data = try ProviderFixtures.data("openai-reasoning-text.sse")
        let (b, transport) = backend([FakeTransport.status(429), FakeTransport.ok(fixture: data)])
        let turn = try await call(RetryingBackend(inner: b, sleep: { _ in }, random: { 0 }))
        #expect(turn.content == [ContentBlock.text("Done.")])
        #expect(transport.requests.count == 2)
    }

    @Test(arguments: [
        #"{"error":{"message":"This model's maximum context length is 128000 tokens.","code":"context_length_exceeded"}}"#,
        #"{"error":{"message":"prompt is too long: 210000 tokens > 200000 maximum"}}"#,
    ])
    func aPromptTooLongBodyTripsTheContextGuard(body: String) {
        #expect(AgentError.http(status: 400, body: body).isPromptTooLong)
    }

    @Test func anUnrelated400IsNotPromptTooLong() {
        #expect(!AgentError.http(status: 400, body: #"{"error":{"message":"invalid tool schema"}}"#).isPromptTooLong)
    }
}
