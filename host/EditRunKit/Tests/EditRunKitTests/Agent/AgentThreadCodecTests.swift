import Testing
import Foundation
@testable import EditRunKit

private let thinkingJSON = #"{"type":"thinking","thinking":"hm","signature":"Zm9v==","extra":{"z":1.0,"a":[true,null]}}"#

private func sampleThread() throws -> AgentThread {
    let opaque = try JSONValue.parse(thinkingJSON)
    let summary = AgentRequestSummary(
        index: 0, prompt: "a counter", firstMessageIndex: 0, outcome: "succeeded", outcomeDetail: nil,
        usage: TokenUsage(input: 5, output: 6, cacheRead: 7, cacheWrite: 8), costUSD: 0.25,
        filesChanged: ["ContentView.swift"],
        log: [AgentLogEntry(id: 0, kind: .toolCall(name: "read_file", target: "App.swift")),
              AgentLogEntry(id: 1, kind: .build(succeeded: true, errorCount: 0))],
        startedAt: Date(timeIntervalSince1970: 1_000), wallTimeSeconds: 12.5)
    return AgentThread(
        schema: 1, model: "claude-opus-5-5",
        messages: [
            AgentMessage(role: .user, content: [.text("hi \u{1F600} \"q\"\n")]),
            AgentMessage(role: .assistant, content: [
                .opaque(opaque),
                .toolUse(id: "t1", name: "write_file", input: try JSONValue.parse(#"{"name":"A.swift","n":1.50}"#),
                         rawInput: #"{"name":"A.swift","n":1.50}"#),
                .toolUse(id: "t2", name: "build", input: nil, rawInput: #"{"na"#),
            ]),
            AgentMessage(role: .user, content: [.toolResult(toolUseID: "t1", text: "ok", isError: false),
                                                .toolResult(toolUseID: "t2", text: "bad", isError: true)]),
        ],
        requests: [summary], baselineHashes: ["A.swift": "abc"], contextTokens: 1234, nextSnapshot: 3)
}

@Suite struct AgentThreadCodecTests {
    @Test func aThreadSavedBeforeProvidersLoadsAsAnthropic() throws {
        var json = try #require(String(data: AgentThreadCodec.encode(sampleThread()), encoding: .utf8))
        json = json.replacingOccurrences(of: #","provider":"anthropic""#, with: "")
        #expect(!json.contains("provider"))
        let decoded = try AgentThreadCodec.decode(Data(json.utf8))
        #expect(decoded.provider == .anthropic)
        #expect(decoded.model == "claude-opus-5-5")
    }

    @Test func theProviderRoundTripsAndFollowsTheModel() throws {
        var thread = try sampleThread()
        thread.provider = .openrouter
        thread.model = "openai/gpt-5.5"
        let data = try AgentThreadCodec.encode(thread)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(#""model":"openai/gpt-5.5","provider":"openrouter""#))
        #expect(try AgentThreadCodec.decode(data) == thread)
    }

    @Test func anUnknownModelDecodesAndResolvesToDefaults() throws {
        var thread = try sampleThread()
        thread.provider = .custom
        thread.model = "mystery-model-9"
        let decoded = try AgentThreadCodec.decode(try AgentThreadCodec.encode(thread))
        let model = ModelMetadataTable.resolve(provider: decoded.provider, id: decoded.model)
        #expect(model.contextWindow == ModelMetadataTable.defaultContextWindow)
        #expect(model.prices == nil)
    }

    @Test func aDeliveredSteerMessageAndItsLogEntrySurviveARoundTrip() throws {
        var steered = try sampleThread()
        let steer = AgentMessage(role: .user, content: [
            .toolResult(toolUseID: "t1", text: "ok", isError: false), .toolResult(toolUseID: "t2", text: "bad", isError: true),
            .text("The user added this while you were working:\n\nmake it \"blue\"")])
        steered.messages[2] = steer
        steered.requests[0].log.append(AgentLogEntry(id: 2, kind: .userAdded(text: "make it \"blue\"")))
        let decoded = try AgentThreadCodec.decode(try AgentThreadCodec.encode(steered))
        #expect(decoded == steered)
        #expect(decoded.messages[2] == steer)
    }

    @Test func roundTripsEveryFieldIncludingOpaqueBlocksByteForByte() throws {
        let thread = try sampleThread()
        let data = try AgentThreadCodec.encode(thread)
        let decoded = try AgentThreadCodec.decode(data)
        #expect(decoded == thread)
        let reencoded = try AgentThreadCodec.encode(decoded)
        #expect(reencoded == data)
        // The opaque block's key order and number text survive, so it re-sends exactly as received.
        guard case .opaque(let block) = decoded.messages[1].content[0] else { Issue.record("not opaque"); return }
        #expect(block.serialized() == thinkingJSON)
    }

    @Test func toolUseWithUnparsedInputKeepsItsRawInput() throws {
        let decoded = try AgentThreadCodec.decode(try AgentThreadCodec.encode(try sampleThread()))
        #expect(decoded.messages[1].content[2] == .toolUse(id: "t2", name: "build", input: nil, rawInput: #"{"na"#))
    }

    @Test func aThreadLargerThanTheToolInputLimitStillLoads() throws {
        let big = String(repeating: "x", count: JSONValue.maxInputBytes + 10)
        let thread = AgentThread.new(model: "m").appendingUserText(big)
        let decoded = try AgentThreadCodec.decode(try AgentThreadCodec.encode(thread))
        #expect(decoded == thread)
    }

    private func attachmentThread() -> AgentThread {
        let shot = AttachmentRef(name: "shot.png", kind: .image, bytes: 2048)
        let summary = AgentRequestSummary(
            index: 0, prompt: "look", firstMessageIndex: 0, outcome: "succeeded", outcomeDetail: nil,
            usage: TokenUsage(), costUSD: nil, filesChanged: [], log: [],
            startedAt: Date(timeIntervalSince1970: 1_000), wallTimeSeconds: 1, attachments: [shot])
        return AgentThread(
            schema: 1, model: "m",
            messages: [
                AgentMessage(role: .user, content: [.attachment(shot), .text("look")]),
                AgentMessage(role: .assistant, content: [.toolUse(id: "t", name: "view_attachment", input: nil, rawInput: "{}")]),
                AgentMessage(role: .user, content: [.toolResult(toolUseID: "t", text: "ok", isError: false, attachment: shot)]),
            ],
            requests: [summary], baselineHashes: nil, contextTokens: 0, nextSnapshot: 1)
    }

    @Test func attachmentBlocksAndAnImageToolResultRoundTrip() throws {
        let thread = attachmentThread()
        let data = try AgentThreadCodec.encode(thread)
        let decoded = try AgentThreadCodec.decode(data)
        #expect(decoded == thread)
        #expect(try AgentThreadCodec.encode(decoded) == data)
    }

    @Test func attachmentsAreStoredByReferenceNeverAsBytes() throws {
        let json = String(decoding: try AgentThreadCodec.encode(attachmentThread()), as: UTF8.self)
        #expect(json.contains(#"{"type":"attachment","name":"shot.png","kind":"image","bytes":2048}"#))
        #expect(!json.contains("base64"))
    }

    private static let shotRef = ScreenshotRef(run: "app-run-1", file: "20261206-agent-Foo/app-run-1/shot.jpg", bytes: 40_000,
                                               width: 393, height: 852, screen: "Screen (393×852 pt):\nText \"Hi\" 0,0,10,10")

    private func screenshotThread() -> AgentThread {
        AgentThread(
            schema: 1, model: "m",
            messages: [
                AgentMessage(role: .user, content: [.text("go")]),
                AgentMessage(role: .assistant, content: [.toolUse(id: "t", name: "run", input: nil, rawInput: "{}")]),
                AgentMessage(role: .user, content: [.toolResult(toolUseID: "t", text: "outcome: running", isError: false,
                                                                screenshots: [Self.shotRef])]),
            ],
            requests: [], baselineHashes: nil, contextTokens: 0, nextSnapshot: 1)
    }

    @Test func aScreenshotToolResultRoundTripsByReferenceNeverAsBytes() throws {
        let thread = screenshotThread()
        let data = try AgentThreadCodec.encode(thread)
        #expect(try AgentThreadCodec.decode(data) == thread)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains(#""screenshot""#) && !json.contains("base64"))
    }

    @Test func aToolResultWithoutAScreenshotWritesNoScreenshotKeyAndOldFilesStillDecode() throws {
        let json = String(decoding: try AgentThreadCodec.encode(attachmentThread()), as: UTF8.self)
        #expect(!json.contains(#""screenshot""#))
        let url = try #require(Bundle.module.url(forResource: "thread-with-attachments", withExtension: "json", subdirectory: "Fixtures"))
        let thread = try AgentThreadCodec.decode(Data(contentsOf: url))
        guard case .toolResult(_, _, _, _, let screenshots) = thread.messages[2].content[0] else { Issue.record("shape"); return }
        #expect(screenshots.isEmpty)
    }

    @Test func aPartialResultKeepsItsScreenshot() throws {
        let partial = AgentPartialResult(toolUseID: "r1", text: "t", isError: false, screenshots: [Self.shotRef])
        #expect(try JSONDecoder().decode(AgentPartialResult.self, from: JSONEncoder().encode(partial)) == partial)
    }

    // MARK: P-11 several screenshots per result

    private static let secondRef = ScreenshotRef(run: "app-run-1", file: "20261206-agent-Foo/app-run-1/step-2.jpg", bytes: 30_000,
                                                 width: 393, height: 852, screen: nil)

    @Test func severalScreenshotsRoundTripInOrder() throws {
        var thread = screenshotThread()
        thread.messages[2] = AgentMessage(role: .user, content: [.toolResult(toolUseID: "t", text: "outcome: running", isError: false,
                                                                             screenshots: [Self.secondRef, Self.shotRef])])
        let data = try AgentThreadCodec.encode(thread)
        #expect(try AgentThreadCodec.decode(data) == thread)
        #expect(String(decoding: data, as: UTF8.self).contains(#""screenshots""#))
    }

    @Test func anOldSingleScreenshotThreadStillDecodes() throws {
        // Written before P-11: one `screenshot` object on the result.
        let json = #"{"schema":1,"model":"m","messages":[{"role":"user","content":[{"type":"text","text":"go"}]},{"role":"assistant","content":[{"type":"tool_use","id":"t","name":"run","input":{},"raw_input":"{}"}]},{"role":"user","content":[{"type":"tool_result","tool_use_id":"t","text":"outcome: running","is_error":false,"screenshot":{"run":"app-run-1","file":"f/app-run-1/shot.jpg","bytes":5,"width":4,"height":3}}]}],"requests":[],"baselineHashes":null,"contextTokens":0,"nextSnapshot":1}"#
        let thread = try AgentThreadCodec.decode(Data(json.utf8))
        guard case .toolResult(_, _, _, _, let screenshots) = thread.messages[2].content[0] else { Issue.record("shape"); return }
        #expect(screenshots == [ScreenshotRef(run: "app-run-1", file: "f/app-run-1/shot.jpg", bytes: 5, width: 4, height: 3, screen: nil)])
    }

    @Test func anOldPartialResultWithOneScreenshotStillDecodes() throws {
        let json = #"{"toolUseID":"r1","text":"t","isError":false,"screenshot":{"run":"app-run-1","file":"f","bytes":5,"width":4,"height":3}}"#
        let partial = try JSONDecoder().decode(AgentPartialResult.self, from: Data(json.utf8))
        #expect(partial.screenshots.map(\.run) == ["app-run-1"])
    }

    @Test func aToolResultWithoutAnAttachmentWritesNoAttachmentKey() throws {
        let json = String(decoding: try AgentThreadCodec.encode(try sampleThread()), as: UTF8.self)
        #expect(!json.contains(#""attachment""#))
    }

    @Test func theAttachmentsFixtureDecodes() throws {
        let url = try #require(Bundle.module.url(forResource: "thread-with-attachments", withExtension: "json",
                                                 subdirectory: "Fixtures"))
        let thread = try AgentThreadCodec.decode(Data(contentsOf: url))
        let shot = AttachmentRef(name: "shot.png", kind: .image, bytes: 2048)
        #expect(thread.messages[0].content.first == .attachment(shot))
        #expect(thread.messages[2].content == [.toolResult(toolUseID: "toolu_1", text: "shot.png (image, 640x480, sent as JPEG)",
                                                           isError: false, attachment: shot)])
        #expect(thread.requests[0].attachments == [shot, AttachmentRef(name: "data.json", kind: .text, bytes: 120)])
    }

    @Test(arguments: ["interrupted-first-request-thread", "thread-before-live-progress"])
    func olderFixturesStillDecodeWithNoAttachments(name: String) throws {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        let thread = try AgentThreadCodec.decode(Data(contentsOf: url))
        #expect(thread.requests.allSatisfy { $0.attachments == nil })
    }

    @Test func anAttachmentBlockWithAnUnknownKindIsCorrupt() throws {
        let bad = #"{"schema":1,"model":"m","messages":[{"role":"user","content":[{"type":"attachment","name":"a.png","kind":"hologram","bytes":1}]}],"requests":[],"baselineHashes":null,"contextTokens":0,"nextSnapshot":1}"#
        #expect(throws: AgentThreadError.self) { try AgentThreadCodec.decode(Data(bad.utf8)) }
    }

    @Test func nilBaselineStaysNil() throws {
        let thread = AgentThread.new(model: "m")
        #expect(try AgentThreadCodec.decode(try AgentThreadCodec.encode(thread)).baselineHashes == nil)
    }

    @Test(arguments: [
        "", "not json", "[]", "{}",
        #"{"schema":2,"model":"m","messages":[],"requests":[],"contextTokens":0,"nextSnapshot":0}"#,
        #"{"schema":1,"model":"m","messages":[{"role":"system","content":[]}],"requests":[],"contextTokens":0,"nextSnapshot":0}"#,
        #"{"schema":1,"model":"m","messages":[{"role":"user","content":[{"type":"mystery"}]}],"requests":[],"contextTokens":0,"nextSnapshot":0}"#,
        #"{"schema":1,"model":"m","messages":[{"role":"user","content":[{"type":"text"}]}],"requests":[],"contextTokens":0,"nextSnapshot":0}"#,
        #"{"schema":1,"model":"m","messages":[],"requests":[{"index":"x"}],"contextTokens":0,"nextSnapshot":0}"#,
    ])
    func corruptOrUnknownDataThrowsATypedError(_ text: String) {
        #expect(throws: AgentThreadError.self) { try AgentThreadCodec.decode(Data(text.utf8)) }
    }

    private func thread(messages: String, baseline: String = "null", nextSnapshot: String = "0") -> Data {
        Data(#"{"schema":1,"model":"m","messages":\#(messages),"requests":[],"baselineHashes":\#(baseline),"contextTokens":0,"nextSnapshot":\#(nextSnapshot)}"#.utf8)
    }
    private let u = #"{"role":"user","content":[{"type":"text","text":"hi"}]}"#
    private let a = #"{"role":"assistant","content":[{"type":"text","text":"ok"}]}"#
    private let aUse = #"{"role":"assistant","content":[{"type":"tool_use","id":"t","name":"build","input":{},"raw_input":"{}"}]}"#
    private func results(_ id: String) -> String {
        #"{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","text":"r","is_error":false}]}"#
    }

    @Test func duplicateBaselineKeysThrowInsteadOfCrashing() {
        let data = thread(messages: "[]", baseline: #"{"A.swift":"x","A.swift":"y"}"#)
        #expect(throws: AgentThreadError.self) { try AgentThreadCodec.decode(data) }
    }

    @Test(arguments: ["-1", "-9223372036854775808"])
    func aNegativeSnapshotCounterIsRejected(_ counter: String) {
        #expect(throws: AgentThreadError.self) { try AgentThreadCodec.decode(thread(messages: "[]", nextSnapshot: counter)) }
    }

    @Test func aWellFormedToolRoundTripDecodes() throws {
        let decoded = try AgentThreadCodec.decode(thread(messages: "[\(u),\(aUse),\(results("t")),\(a)]"))
        #expect(decoded.messages.count == 4)
    }

    @Test(arguments: [
        "[{\"role\":\"assistant\",\"content\":[]}]",
        "[USER,USER]",
        "[USER,ASSISTANT,ASSISTANT]",
        "[USER,TOOLUSE,USER]",
        "[USER,TOOLUSE,ASSISTANT]",
        "[USER,TOOLUSE,RESULT_X]",
        "[USER,ASSISTANT,RESULT_X]",
        "[RESULT_T]",
    ])
    func aThreadThatCouldNotBeSentIsRejectedAsInvalid(_ shape: String) {
        let json = shape.replacingOccurrences(of: "USER", with: u).replacingOccurrences(of: "TOOLUSE", with: aUse)
            .replacingOccurrences(of: "ASSISTANT", with: a)
            .replacingOccurrences(of: "RESULT_X", with: results("x")).replacingOccurrences(of: "RESULT_T", with: results("t"))
        #expect(throws: AgentThreadError.self) { try AgentThreadCodec.decode(thread(messages: json)) }
    }

    @Test func readingStopsAtTheCapInsteadOfLoadingTheWholeFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Read-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(repeating: 0x20, count: 11).write(to: url)
        #expect(throws: AgentThreadError.self) { try AgentThreadCodec.read(from: url, maxBytes: 10) }
        #expect(try AgentThreadCodec.read(from: url, maxBytes: 11).count == 11)
    }

    @Test func appendingUserTextMergesIntoATrailingUserMessage() {
        let thread = AgentThread.new(model: "m")
            .appendingUserText("one")
            .appendingUserText("two")
        #expect(thread.messages == [AgentMessage(role: .user, content: [.text("one"), .text("two")])])
    }

    @Test func appendingUserTextAfterToolResultsKeepsTheResultsFirst() {
        var thread = AgentThread.new(model: "m")
        thread.messages = [AgentMessage(role: .assistant, content: [.text("x")]),
                           AgentMessage(role: .user, content: [.toolResult(toolUseID: "t", text: "r", isError: false)])]
        let appended = thread.appendingUserText("next")
        #expect(appended.messages.count == 2)
        #expect(appended.messages[1].content == [.toolResult(toolUseID: "t", text: "r", isError: false), .text("next")])
    }

    @Test func appendingUserTextAfterAnAssistantMessageAddsAMessage() {
        var thread = AgentThread.new(model: "m")
        thread.messages = [AgentMessage(role: .user, content: [.text("a")]),
                           AgentMessage(role: .assistant, content: [.text("b")])]
        let appended = thread.appendingUserText("c")
        #expect(appended.messages.count == 3)
        #expect(appended.messages[2] == AgentMessage(role: .user, content: [.text("c")]))
        #expect(thread.messages.count == 2)
    }

    // MARK: Pending ask (checkpointed while the agent waits for the user)

    @Test func aDanglingAssistantToolUseAtTheTailDecodes() throws {
        let decoded = try AgentThreadCodec.decode(thread(messages: "[\(u),\(aUse)]"))
        #expect(decoded.messages.count == 2)
        #expect(decoded.messages[1].role == .assistant)
    }

    @Test func aDanglingToolUseInTheMiddleStillThrows() {
        let json = "[\(u),\(aUse),\(u),\(a)]"
        #expect(throws: AgentThreadError.self) { try AgentThreadCodec.decode(thread(messages: json)) }
    }

    @Test func aPendingRequestRoundTripsAndOldFilesHaveNone() throws {
        var pending = try sampleThread()
        pending.pendingRequest = AgentPendingRequest(
            index: 2, prompt: "a \"habit\" tracker", firstMessageIndex: 0, startedAt: Date(timeIntervalSince1970: 2_000),
            progress: .init(turns: 3, builds: 1, askRounds: 1, questionRounds: [QuestionRound(asked: 2, answered: 1)],
                            usage: TokenUsage(input: 1, output: 2), knownCostUSD: 0.125, servedModels: ["m"],
                            log: [AgentLogEntry(id: 0, kind: .askedQuestions(count: 2))], dirty: true, wallTimeSeconds: 9.5))
        let decoded = try AgentThreadCodec.decode(try AgentThreadCodec.encode(pending))
        #expect(decoded == pending)
        #expect(try AgentThreadCodec.decode(thread(messages: "[]")).pendingRequest == nil)
        let plain = String(decoding: try AgentThreadCodec.encode(try sampleThread()), as: UTF8.self)
        #expect(!plain.contains("pendingRequest"))
    }

    @Test func aPendingRecordWithoutWaitingForDecodesAsAnAnswerAndAnAnswerEncodesWithoutIt() throws {
        let progress = #"{"turns":1,"builds":0,"failedBuilds":0,"askRounds":1,"questionRounds":[],"usage":{"input":1,"output":2,"cacheRead":0,"cacheWrite":0},"knownCostUSD":0,"hasUnpricedTurn":false,"servedModels":[],"log":[],"lastBuildSucceeded":false,"dirty":false,"wallTimeSeconds":3}"#
        let old = #"{"index":1,"prompt":"p","firstMessageIndex":0,"startedAt":5,"progress":\#(progress)}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        let decoded = try decoder.decode(AgentPendingRequest.self, from: Data(old.utf8))
        #expect(decoded.waitingFor == .answer)
        var thread = try sampleThread()
        thread.pendingRequest = decoded
        #expect(!String(decoding: try AgentThreadCodec.encode(thread), as: UTF8.self).contains("waitingFor"))
    }

    @Test func aPausedPendingRequestRoundTripsItsPartialResults() throws {
        for waiting in [AgentPause.finalCheck,
                        .run(toolUseID: "r1", partialResults: [AgentPartialResult(toolUseID: "w1", text: "wrote \"A\"", isError: false),
                                                              AgentPartialResult(toolUseID: "b1", text: "failed", isError: true)])] {
            var thread = try sampleThread()
            thread.pendingRequest = AgentPendingRequest(
                index: 0, prompt: "p", firstMessageIndex: 0, startedAt: Date(timeIntervalSince1970: 5),
                progress: .init(turns: 1), waitingFor: waiting)
            #expect(try AgentThreadCodec.decode(AgentThreadCodec.encode(thread)).pendingRequest?.waitingFor == waiting)
        }
    }

    @Test func theStoppedInBackgroundLogKindMatchesItsSavedForm() throws {
        let json = #"""
        {"schema":1,"model":"m","messages":[],"baselineHashes":null,"contextTokens":0,"nextSnapshot":0,
         "requests":[{"index":0,"prompt":"p","firstMessageIndex":0,"outcome":"cancelled","usage":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0},
          "filesChanged":[],"startedAt":1000,"wallTimeSeconds":2,"log":[{"id":0,"kind":{"stoppedInBackground":{}}}]}]}
        """#
        let decoded = try AgentThreadCodec.decode(Data(json.utf8))
        #expect(decoded.requests[0].log.map(\.kind) == [.stoppedInBackground])
        #expect(try AgentThreadCodec.decode(AgentThreadCodec.encode(decoded)) == decoded)
    }

    @Test func aThreadSavedBeforeQuestionsExistedStillDecodesWithEveryLogKind() throws {
        let json = #"""
        {"schema":1,"model":"claude-opus-5-5","messages":[],"baselineHashes":null,"contextTokens":10,"nextSnapshot":1,
         "requests":[{"index":0,"prompt":"p","firstMessageIndex":0,"outcome":"succeeded","usage":{"input":1,"output":2,"cacheRead":3,"cacheWrite":4},
          "costUSD":0.5,"filesChanged":["A.swift"],"startedAt":1000,"wallTimeSeconds":2.5,
          "log":[{"id":0,"kind":{"toolCall":{"name":"read_file","target":"App.swift"}}},
                 {"id":1,"kind":{"toolCall":{"name":"build"}}},
                 {"id":2,"kind":{"fileWritten":{"name":"A.swift","bytes":120}}},
                 {"id":3,"kind":{"fileDeleted":{"name":"B.swift"}}},
                 {"id":4,"kind":{"build":{"succeeded":false,"errorCount":2}}},
                 {"id":5,"kind":{"toolError":{"name":"write_file","message":"bad"}}},
                 {"id":6,"kind":{"turnUsage":{"turn":1,"usage":{"input":1,"output":2,"cacheRead":3,"cacheWrite":4},"costUSD":0.1}}}]}]}
        """#
        let decoded = try AgentThreadCodec.decode(Data(json.utf8))
        #expect(decoded.pendingRequest == nil)
        #expect(decoded.requests[0].questions == nil)
        #expect(decoded.requests[0].designGuideReads == nil && decoded.requests[0].docsLookups == nil)
        #expect(decoded.requests[0].log.map(\.kind) == [
            .toolCall(name: "read_file", target: "App.swift"), .toolCall(name: "build", target: nil),
            .fileWritten(name: "A.swift", bytes: 120), .fileDeleted(name: "B.swift"),
            .build(succeeded: false, errorCount: 2), .toolError(name: "write_file", message: "bad"),
            .turnUsage(turn: 1, usage: TokenUsage(input: 1, output: 2, cacheRead: 3, cacheWrite: 4), costUSD: 0.1),
        ])
    }

    @Test func guidanceLogKindsAndCountsRoundTrip() throws {
        var thread = try sampleThread()
        thread.requests[0].log = [AgentLogEntry(id: 0, kind: .readDesignGuide(topic: "overview")),
                                  AgentLogEntry(id: 1, kind: .lookedUpDocs(path: "documentation/swiftui/list", label: "SwiftUI › List"))]
        thread.requests[0].designGuideReads = 1
        thread.requests[0].docsLookups = 1
        #expect(try AgentThreadCodec.decode(try AgentThreadCodec.encode(thread)) == thread)
    }

    @Test func theBuildSettingsTheAgentWasToldRoundTripAndAreAbsentInOlderThreads() throws {
        var thread = try sampleThread()
        #expect(thread.buildSettings == nil)
        #expect(try AgentThreadCodec.decode(try AgentThreadCodec.encode(thread)).buildSettings == nil)
        thread.buildSettings = BuildSettings(swiftMode: .six, customFlags: ["A"])
        #expect(try AgentThreadCodec.decode(try AgentThreadCodec.encode(thread)) == thread)
    }
}
