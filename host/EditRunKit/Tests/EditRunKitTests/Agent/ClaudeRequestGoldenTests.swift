import Testing
import Foundation
@testable import EditRunKit

/// Characterization of the Anthropic request: exact URL, headers and body bytes. Recorded before the provider
/// refactor and never re-recorded casually: a diff here means Claude requests changed on the wire.
/// To record (only for a deliberate wire change): `GOLDEN_RECORD=1 swift test --filter ClaudeRequestGoldenTests`.
@Suite struct ClaudeRequestGoldenTests {
    static let key = "sk-ant-GOLDEN"
    static let image: JSONValue = .object([
        "type": .string("image"),
        "source": .object(["type": .string("base64"), "media_type": .string("image/png"), "data": .string("iVBORw0KGgo=")]),
    ])

    static let messages: [AgentMessage] = [
        AgentMessage(role: .user, content: [.text("Build a tip calculator"), .opaque(image),
                                            .attachment(AttachmentRef(name: "sketch.png", kind: .image, bytes: 2048))]),
        AgentMessage(role: .assistant, content: [
            .opaque(.object(["type": .string("thinking"), "thinking": .string("plan"), "signature": .string("sig==")])),
            .text("Reading the file."),
            .toolUse(id: "toolu_1", name: "read_file", input: .object(["name": .string("App.swift")]), rawInput: ""),
            .toolUse(id: "toolu_2", name: "run", input: nil, rawInput: "{\"wai"),
        ]),
        AgentMessage(role: .user, content: [
            .toolResult(toolUseID: "toolu_1", text: "import SwiftUI", isError: false),
            .toolResult(toolUseID: "toolu_2", text: "Ran", isError: true,
                        screenshots: [ScreenshotRef(run: "r1", file: "shot.png", bytes: 99, width: 10, height: 20, screen: nil)]),
            .opaque(.object(["type": .string("tool_result"), "tool_use_id": .string("toolu_9"),
                             "content": .array([image])])),
            .text("Keep going"),
        ]),
    ]

    static func tools() -> [ToolSpec] {
        let specs = AgentTools.specs(webSearch: true)
        precondition(specs.count > 20, "the golden needs more tools than the strict cap")
        return specs
    }

    private func check(drop: Bool, golden name: String) throws {
        let request = try ClaudeRequest.make(apiKey: Self.key, model: .opus, system: "You are a golden test.",
                                             messages: Self.messages, tools: Self.tools(), dropMismatchedThinking: drop)
        let headers = (request.allHTTPHeaderFields ?? [:]).sorted { $0.key.lowercased() < $1.key.lowercased() }
            .map { "\($0.key.lowercased()): \($0.value)" }.joined(separator: "\n")
        let actual = ["\(request.httpMethod ?? "?") \(request.url?.absoluteString ?? "?")", headers,
                      String(decoding: request.httpBody ?? Data(), as: UTF8.self)].joined(separator: "\n\n") + "\n"
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/claude/\(name)")
        if ProcessInfo.processInfo.environment["GOLDEN_RECORD"] == "1" {
            try actual.write(to: url, atomically: true, encoding: .utf8)
        }
        let expected = try String(contentsOf: url, encoding: .utf8)
        #expect(actual == expected)
    }

    @Test func anthropicRequestBytes() throws { try check(drop: false, golden: "golden-request.txt") }
    @Test func anthropicRequestBytesDroppingMismatchedThinking() throws { try check(drop: true, golden: "golden-request-drop.txt") }
}
