import Testing
import Foundation
@testable import EditRunKit

@Suite struct ChatTitleTests {
    @Test func shortPromptIsKeptWhole() {
        #expect(ChatTitle.fallback(prompt: "Add a settings screen") == "Add a settings screen")
    }

    @Test func longPromptCutsAtAWordBoundaryWithinTheLimit() {
        let title = ChatTitle.fallback(prompt: "Add a settings screen with a dark mode toggle and notifications")
        #expect(title == "Add a settings screen with a dark mode")
        #expect(title.count <= ChatTitle.maxLength)
    }

    @Test func promptExactlyAtTheLimitIsNotCut() {
        let prompt = String(repeating: "a", count: ChatTitle.maxLength)
        #expect(ChatTitle.fallback(prompt: prompt) == prompt)
    }

    @Test func wordEndingExactlyAtTheLimitIsKept() {
        let kept = String(repeating: "a", count: 20) + " " + String(repeating: "b", count: 19) // 40 characters
        #expect(ChatTitle.fallback(prompt: kept + " c") == kept)
    }

    @Test func wordCrossingTheLimitIsDropped() {
        let prompt = String(repeating: "a", count: 20) + " " + String(repeating: "b", count: 20) // 41 characters
        #expect(ChatTitle.fallback(prompt: prompt) == String(repeating: "a", count: 20))
    }

    @Test func singleLongWordIsHardCut() {
        let title = ChatTitle.fallback(prompt: String(repeating: "x", count: 100))
        #expect(title.count == ChatTitle.maxLength)
    }

    @Test func usesTheFirstNonEmptyLineOnly() {
        #expect(ChatTitle.fallback(prompt: "\n  \n  Make it blue \nand also red") == "Make it blue")
    }

    @Test func emptyPromptBecomesUntitled() {
        #expect(ChatTitle.fallback(prompt: " \n ") == ChatTitle.untitled)
    }

    @Test func sanitizeStripsQuotesAndPunctuation() {
        #expect(ChatTitle.sanitize(modelOutput: "\"Fix Login Bug.\"") == "Fix Login Bug")
        #expect(ChatTitle.sanitize(modelOutput: "Title: Dark Mode!") == "Title Dark Mode")
    }

    @Test func sanitizeCollapsesWhitespaceAndCapsLength() {
        let out = ChatTitle.sanitize(modelOutput: "A   very\nlong title that keeps going well past the forty character limit")
        #expect(out == "A very long title that keeps going well")
        #expect((out?.count ?? 99) <= ChatTitle.maxLength)
    }

    @Test func sanitizeReturnsNilWhenNothingIsLeft() {
        #expect(ChatTitle.sanitize(modelOutput: "") == nil)
        #expect(ChatTitle.sanitize(modelOutput: " \"…\" ") == nil)
    }

    @Test func summaryIsTheLastAssistantTextOfRequestZero() {
        var thread = AgentThread.new(model: "m")
        thread.messages = [
            AgentMessage(role: .user, content: [.text("do it")]),
            AgentMessage(role: .assistant, content: [.text("working"), .toolUse(id: "1", name: "list_files", input: nil, rawInput: "{}")]),
            AgentMessage(role: .user, content: [.toolResult(toolUseID: "1", text: "ok", isError: false)]),
            AgentMessage(role: .assistant, content: [.text("All done, added the screen.")]),
            AgentMessage(role: .user, content: [.text("next")]),
            AgentMessage(role: .assistant, content: [.text("second request answer")]),
        ]
        thread.requests = [req(0, first: 0, detail: "fallback"), req(1, first: 4, detail: nil)]
        #expect(ChatTitle.summaryText(of: thread) == "All done, added the screen.")
    }

    @Test func summaryFallsBackToOutcomeDetail() {
        var thread = AgentThread.new(model: "m")
        thread.messages = [AgentMessage(role: .user, content: [.text("do it")])]
        thread.requests = [req(0, first: 0, detail: "Stopped at the cap")]
        #expect(ChatTitle.summaryText(of: thread) == "Stopped at the cap")
    }

    @Test func summaryIsTruncated() {
        var thread = AgentThread.new(model: "m")
        thread.messages = [AgentMessage(role: .user, content: [.text("x")]),
                           AgentMessage(role: .assistant, content: [.text(String(repeating: "z", count: 5_000))])]
        thread.requests = [req(0, first: 0, detail: nil)]
        #expect(ChatTitle.summaryText(of: thread).count == ChatTitle.summaryLimit)
    }

    @Test func firstPromptLeavesOutTheAttachedLine() {
        let shot = AttachmentRef(name: "shot.png", kind: .image, bytes: 10)
        var thread = AgentThread.new(model: "m")
        thread = thread.appendingUserContent([.attachment(shot), .text("Make it blue\n\nAttached (in order): 1. shot.png (image, 10 B)\n\nThe project currently contains these files:\n- App.swift")])
        #expect(ChatTitle.firstPrompt(in: thread) == "Make it blue")
    }

    @Test func firstPromptIsTheUserTextWithoutTheChangeNoteOrFileList() {
        var thread = AgentThread.new(model: "m")
        thread.messages = [AgentMessage(role: .user, content: [.text(
            "Files changed by the user since your last turn: A.swift\n\nMake it blue\nand red\n\nThe project currently contains these files:\n- A.swift")])]
        #expect(ChatTitle.firstPrompt(in: thread) == "Make it blue\nand red")
        #expect(ChatTitle.firstPrompt(in: .new(model: "m")) == nil)
    }

    private func req(_ index: Int, first: Int, detail: String?) -> AgentRequestSummary {
        AgentRequestSummary(index: index, prompt: "p", firstMessageIndex: first, outcome: "done", outcomeDetail: detail,
                            usage: TokenUsage(), costUSD: nil, filesChanged: [], log: [],
                            startedAt: Date(timeIntervalSince1970: 0), wallTimeSeconds: 1)
    }
}
