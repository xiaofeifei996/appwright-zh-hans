import Testing
import Foundation
@testable import EditRunKit

private func use(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func user(_ blocks: ContentBlock...) -> AgentMessage { AgentMessage(role: .user, content: blocks) }
private func assistant(_ blocks: ContentBlock...) -> AgentMessage { AgentMessage(role: .assistant, content: blocks) }
private func result(_ id: String, _ text: String, error: Bool = false) -> ContentBlock { .toolResult(toolUseID: id, text: text, isError: error) }

private let pageText = "# Tide API — Docs — https://api.example.org/tides\n\nOutline (3 sections):\n1. Intro — 1 KB\n\n" + String(repeating: "body ", count: 400)
private let searchText = "Web results for “tide api”:\n1. T1\n   https://t1.example/\n   s1"

/// Request 1 reads a page, searches and writes a file; request 2 starts at index 5.
private func twoRequestThread() -> [AgentMessage] {
    [
        user(.text("first prompt")),
        assistant(use("r1", "read_page", #"{"url":"https://api.example.org/tides","section":2}"#),
                  use("s1", "web_search", #"{"query":"tide api"}"#), use("w1", "write_file", #"{"name":"A.swift","contents":"x"}"#)),
        user(result("r1", pageText), result("s1", searchText), result("w1", "Wrote A.swift (1 bytes).")),
        assistant(.text("Done.")),
        user(.text("second prompt")),
        assistant(use("r2", "read_page", #"{"url":"https://api.example.org/other"}"#)),
        user(result("r2", pageText.replacingOccurrences(of: "Tide API — Docs", with: "Other"))),
    ]
}

@Suite struct WebHistoryCompactorTests {
    @Test func onlyResultsBeforeTheCurrentRequestAreStubbed() {
        let thread = twoRequestThread()
        let compacted = WebHistoryCompactor.compact(thread, before: 4)
        #expect(compacted.count == thread.count)
        guard case .toolResult(_, let readStub, false, _, _) = compacted[2].content[0] else { Issue.record("shape"); return }
        #expect(readStub == "[Read Tide API — Docs (https://api.example.org/tides) earlier; call read_page again if needed.]")
        guard case .toolResult(_, let searchStub, false, _, _) = compacted[2].content[1] else { Issue.record("shape"); return }
        #expect(searchStub == "[Searched the web for \"tide api\" earlier; search again if needed.]")
        #expect(compacted[2].content[2] == thread[2].content[2], "other tools are left alone")
        #expect(compacted[6] == thread[6], "the current request keeps its page text")
    }

    @Test func toolUseBlocksAndOtherMessagesAreUnchanged() {
        let thread = twoRequestThread()
        let compacted = WebHistoryCompactor.compact(thread, before: 4)
        for index in [0, 1, 3, 4, 5] { #expect(compacted[index] == thread[index]) }
    }

    @Test func runningItTwiceGivesTheSameOutput() {
        let once = WebHistoryCompactor.compact(twoRequestThread(), before: 4)
        #expect(WebHistoryCompactor.compact(once, before: 4) == once)
    }

    @Test func errorsAndUnmatchedResultsStayAsTheyAre() {
        let thread = [
            user(.text("p")),
            assistant(use("r1", "read_page", #"{"url":"https://e.com"}"#), use("s1", "web_search", #"{"query":"q"}"#)),
            user(result("r1", "Can't read that page: the server answered HTTP 404.", error: true), result("s1", "Web search failed: offline", error: true),
                 result("ghost", pageText)),
            assistant(.text("ok")), user(.text("next")),
        ]
        #expect(WebHistoryCompactor.compact(thread, before: 4) == thread)
    }

    @Test func aPageWithoutAParsableTitleLineFallsBackToItsHost() {
        let thread = [
            user(.text("p")), assistant(use("r1", "read_page", #"{"url":"https://docs.example.org/a"}"#)),
            user(result("r1", "just some text")), assistant(.text("ok")), user(.text("next")),
        ]
        guard case .toolResult(_, let stub, _, _, _) = WebHistoryCompactor.compact(thread, before: 4)[2].content[0] else { Issue.record("shape"); return }
        #expect(stub == "[Read docs.example.org (https://docs.example.org/a) earlier; call read_page again if needed.]")
    }

    @Test func aThreadWithNothingToStubComesBackIdentical() {
        let thread = [user(.text("hi")), assistant(.text("hello"))]
        #expect(WebHistoryCompactor.compact(thread, before: 2) == thread)
        #expect(WebHistoryCompactor.compact([], before: 0) == [])
    }
}

private final class StubBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

@MainActor @Suite struct WebHistoryRunnerTests {
    @Test func theRequestBodyCarriesStubsWhileTheRunnerKeepsTheFullText() async throws {
        let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("WebHistory-\(UUID().uuidString)"))
        let project = try store.create(name: "T")
        let backend = ScriptedBackend([.turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-opus-5-5"))])
        let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true })
        let runner = AgentRunner(backend: backend, executor: executor, model: .opus, requestStart: 4)
        var thread = Array(twoRequestThread().prefix(5))
        thread[2] = user(result("r1", pageText), result("s1", searchText), result("w1", "Wrote A.swift (1 bytes)."))
        await runner.run(messages: thread, prompt: "second prompt")

        let sent = try #require(backend.requests.first?.messages)
        guard case .toolResult(_, let sentText, _, _, _) = sent[2].content[0] else { Issue.record("shape"); return }
        #expect(sentText.hasPrefix("[Read Tide API — Docs"))
        guard case .toolResult(_, let keptText, _, _, _) = runner.messages[2].content[0] else { Issue.record("shape"); return }
        #expect(keptText == pageText)
    }
}
