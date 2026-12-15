import Testing
import Foundation
@testable import EditRunKit

private func call(_ backend: ClaudeBackend, onDelta: @escaping @Sendable (AgentDelta) -> Void = { _ in }) async throws -> AgentTurn {
    try await backend.turn(system: "s", messages: [AgentMessage(role: .user, content: [.text("hi")])],
                           tools: AgentTools.specs, onDelta: onDelta)
}

private func backend(_ replies: [FakeTransport.Reply]) -> (ClaudeBackend, FakeTransport) {
    let transport = FakeTransport(replies)
    return (ClaudeBackend(apiKey: sentinelKey, model: .opus, transport: transport), transport)
}

/// Every string a caller could surface from a thrown error.
private func surfaces(_ error: any Error) -> [String] {
    [String(describing: error), String(reflecting: error), error.localizedDescription]
}

@Suite struct ClaudeBackendTests {
    @Test func streams200ThroughTheAccumulator() async throws {
        let data = try fixture("thinking_two_parallel_tool_uses")
        let (b, transport) = backend([FakeTransport.ok(fixture: data)])
        let turn = try await call(b)
        #expect(turn == (try replay(data)))
        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "x-api-key") == sentinelKey)
        #expect(request.url?.path == "/v1/messages")
    }

    @Test func forwardsLiveDeltas() async throws {
        let (b, _) = backend([FakeTransport.ok(fixture: try fixture("text_end_turn"))])
        let seen = Box<[AgentDelta]>([])
        _ = try await call(b) { d in seen.mutate { $0.append(d) } }
        #expect(seen.value == [.text("Hé"), .text("llo ✓ wörld")])
    }

    @Test func maps401ToUnauthorized() async {
        let (b, _) = backend([FakeTransport.status(401, body: #"{"error":"bad key"}"#)])
        await #expect(throws: AgentError.unauthorized) { try await call(b) }
    }

    @Test func maps429ToRateLimitedReadingRetryAfter() async {
        let (b, _) = backend([FakeTransport.status(429, headers: ["retry-after": "17"])])
        await #expect(throws: AgentError.rateLimited(retryAfter: 17)) { try await call(b) }
    }

    @Test func rateLimitedWithoutHeaderHasNoRetryAfter() async {
        let (b, _) = backend([FakeTransport.status(429)])
        await #expect(throws: AgentError.rateLimited(retryAfter: nil)) { try await call(b) }
    }

    @Test func maps529ToOverloaded() async {
        let (b, _) = backend([FakeTransport.status(529)])
        await #expect(throws: AgentError.overloaded) { try await call(b) }
    }

    @Test func otherStatusesPassTheBodyThrough() async {
        let body = #"{"type":"error","error":{"type":"invalid_request_error","message":"max_tokens too big"}}"#
        let (b, _) = backend([FakeTransport.status(400, body: body)])
        await #expect(throws: AgentError.http(status: 400, body: body)) { try await call(b) }
    }

    @Test func urlErrorsMapToNetwork() async {
        let (b, _) = backend([.failure(URLError(.notConnectedToInternet))])
        do { _ = try await call(b); Issue.record("expected throw") }
        catch { guard case AgentError.network = error else { Issue.record("got \(error)"); return } }
    }

    @Test func urlCancellationMapsToCancelled() async {
        let (b, _) = backend([.failure(URLError(.cancelled))])
        await #expect(throws: AgentError.cancelled) { try await call(b) }
    }

    @Test func aStreamThatDiesMidwayMapsToNetwork() async throws {
        let half = try fixture("text_end_turn").prefix(300)
        let (b, _) = backend([.response(status: 200, chunks: [Data(half)], endsWith: URLError(.networkConnectionLost))])
        do { _ = try await call(b); Issue.record("expected throw") }
        catch { guard case AgentError.network = error else { Issue.record("got \(error)"); return } }
    }

    @Test func aStreamThatEndsEarlyIsAnInvalidResponse() async throws {
        let half = try fixture("text_end_turn").prefix(300)
        let (b, _) = backend([.response(status: 200, chunks: [Data(half)])])
        await #expect(throws: AgentError.invalidResponse("stream ended early")) { try await call(b) }
    }

    @Test func midstreamOverloadedErrorEventSurfacesAsOverloaded() async throws {
        let (b, _) = backend([FakeTransport.ok(fixture: try fixture("midstream_overloaded_error"))])
        await #expect(throws: AgentError.overloaded) { try await call(b) }
    }

    @Test func errorsNeverContainTheKeyEvenWhenTheServerEchoesIt() async {
        let echo = "invalid x-api-key \(sentinelKey) (also \(sentinelKey))"
        let replies: [FakeTransport.Reply] = [
            FakeTransport.status(400, body: echo),
            FakeTransport.status(500, body: echo),
            .failure(URLError(.badURL, userInfo: [NSLocalizedDescriptionKey: echo])),
            .response(status: 200, chunks: [Data("event: error\ndata: {\"type\":\"error\",\"error\":{\"type\":\"api_error\",\"message\":\"\(echo)\"}}\n\n".utf8)]),
        ]
        let (b, _) = backend(replies)
        for _ in replies {
            do { _ = try await call(b); Issue.record("expected throw") }
            catch { for text in surfaces(error) { #expect(!text.contains(sentinelKey), "leaked in: \(text)") } }
        }
    }

    @Test func aMalformedKeyIsUnauthorizedWithoutAnyRequest() async {
        let transport = FakeTransport([])
        let b = ClaudeBackend(apiKey: "bad key\n", model: .opus, transport: transport)
        await #expect(throws: AgentError.unauthorized) { try await call(b) }
        #expect(transport.requests.isEmpty)
    }

    @Test func theBackendNeverRevealsItsKeyThroughDescriptionOrReflection() {
        let b = ClaudeBackend(apiKey: sentinelKey, model: .opus, transport: FakeTransport([]))
        var dumped = ""
        dump(b, to: &dumped)
        let texts = [String(describing: b), String(reflecting: b), "\(b)", dumped,
                     Mirror(reflecting: b).children.map { String(describing: $0.value) }.joined()]
        for text in texts {
            #expect(!text.contains(sentinelKey), "leaked in: \(text)")
            #expect(!text.contains("TEST-SENTINEL"), "leaked in: \(text)")
        }
        #expect(String(describing: b).contains("claude-opus-5-5"))
    }

    // MARK: Thinking-signature safety net

    private static let signatureBody = #"{"type":"error","error":{"type":"invalid_request_error","message":"messages.1.content.0: Invalid `signature` in `thinking` block. The block is bound to a different conversation."}}"#
    private static let signedHistory = [
        AgentMessage(role: .user, content: [.text("a")]),
        AgentMessage(role: .assistant, content: [.opaque(.object(["type": .string("thinking"), "signature": .string("s")])), .text("b")]),
        AgentMessage(role: .user, content: [.text("c")]),
    ]

    private func okReply(headers: [String: String] = [:]) throws -> FakeTransport.Reply {
        .response(status: 200, headers: headers, chunks: [try fixture("text_end_turn")])
    }

    @Test func aSignatureRejectionIsRetriedOnceWithDropBlockAndReportsTheDrop() async throws {
        let (b, transport) = backend([FakeTransport.status(400, body: Self.signatureBody),
                                      try okReply(headers: ["anthropic-thinking-prefix-mismatch": "tools_changed"])])
        let turn = try await b.turn(system: "s", messages: Self.signedHistory, tools: AgentTools.specs, onDelta: { _ in })
        #expect(transport.requests.count == 2)
        let first = try #require(transport.requests.first), second = try #require(transport.requests.last)
        #expect(first.value(forHTTPHeaderField: "anthropic-beta") == ClaudeRequest.fallbackBeta)
        let firstBody = try JSONValue.parse(try #require(first.httpBody))
        #expect(firstBody["thinking"]?["block_binding"] == nil)
        #expect(second.value(forHTTPHeaderField: "anthropic-beta") == "\(ClaudeRequest.fallbackBeta),thinking-binding-controls-2026-08-01")
        let secondBody = try JSONValue.parse(try #require(second.httpBody))
        let thinking = try #require(secondBody["thinking"])
        #expect(thinking.serialized() == #"{"type":"adaptive","display":"summarized","block_binding":{"prefix_mismatch_behavior":"drop_block"}}"#)
        #expect(turn.thinkingDrop?.prefixMismatch == "tools_changed")
        #expect(turn.thinkingDrop?.detail.contains("tools_changed") == true)
    }

    @Test func aRejectionTheRetryDoesNotFixSurfacesAfterExactlyOneRetry() async throws {
        let (b, transport) = backend([FakeTransport.status(400, body: Self.signatureBody),
                                      FakeTransport.status(400, body: Self.signatureBody)])
        await #expect(throws: AgentError.http(status: 400, body: Self.signatureBody)) {
            try await b.turn(system: "s", messages: Self.signedHistory, tools: AgentTools.specs, onDelta: { _ in })
        }
        #expect(transport.requests.count == 2)
    }

    @Test func noRetryWithoutThinkingInTheHistoryOrForOtherBadRequests() async throws {
        let (plain, plainTransport) = backend([FakeTransport.status(400, body: Self.signatureBody)])
        await #expect(throws: AgentError.self) { _ = try await call(plain) }
        #expect(plainTransport.requests.count == 1)

        let (other, otherTransport) = backend([FakeTransport.status(400, body: "bad tool schema")])
        await #expect(throws: AgentError.http(status: 400, body: "bad tool schema")) {
            try await other.turn(system: "s", messages: Self.signedHistory, tools: AgentTools.specs, onDelta: { _ in })
        }
        #expect(otherTransport.requests.count == 1)
    }

    @Test func askingToDropUpFrontSendsDropBlockOnTheFirstTry() async throws {
        let (b, transport) = backend([try okReply()])
        let turn = try await b.turn(system: "s", messages: Self.signedHistory, tools: AgentTools.specs,
                                    dropMismatchedThinking: true, onDelta: { _ in })
        #expect(transport.requests.count == 1)
        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "anthropic-beta")?.contains("thinking-binding-controls-2026-08-01") == true)
        let body = try JSONValue.parse(try #require(request.httpBody))
        #expect(body["thinking"]?["block_binding"]?["prefix_mismatch_behavior"] == .string("drop_block"))
        #expect(turn.thinkingDrop != nil)
    }

    @Test func aURLErrorKeepsItsCodeInTheErrorMessage() async {
        let (b, _) = backend([.failure(URLError(.timedOut))])
        let error = await #expect(throws: AgentError.self) { _ = try await call(b) }
        #expect(error?.localizedDescription.contains("-1001") == true)
        guard case .network(_, let code)? = error else { Issue.record("got \(String(describing: error))"); return }
        #expect(code == URLError.timedOut.rawValue)
    }

    @Test func aTurnServedWithoutTheRetryReportsNoDrop() async throws {
        let (b, _) = backend([try okReply()])
        #expect(try await call(b).thinkingDrop == nil)
    }
}
