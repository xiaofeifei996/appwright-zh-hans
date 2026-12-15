import Testing
@testable import EditRunKit

private func preview(name: String? = "A.swift", lines: Int = 3) -> ToolInputPreview {
    ToolInputPreview(index: 1, tool: "write_file", name: name, tailLines: ["a", "b"], lineCount: lines, isFinal: false)
}

@Suite struct AgentStreamTextLiveWriteTests {
    @Test func aPreviewSetsTheLiveWrite() {
        let stream = AgentStreamText().applying(.toolInput(preview()), turn: 1)
        #expect(stream.liveWrite == preview())
    }

    @Test func aNewerPreviewReplacesTheOlderOne() {
        let stream = AgentStreamText().applying(.toolInput(preview(lines: 3)), turn: 1)
            .applying(.toolInput(preview(lines: 9)), turn: 1)
        #expect(stream.liveWrite?.lineCount == 9)
    }

    @Test func textAndThinkingDeltasKeepTheLiveWrite() {
        let stream = AgentStreamText().applying(.toolInput(preview()), turn: 1)
            .applying(.text("hello"), turn: 1).applying(.thinking("hm"), turn: 1)
        #expect(stream.liveWrite == preview())
        #expect(stream.text == "hello")
    }

    @Test func aToolStartForAnotherBlockClearsIt() {
        let stream = AgentStreamText().applying(.toolInput(preview()), turn: 1).applying(.toolStart(name: "write_file"), turn: 1)
        #expect(stream.liveWrite == nil)
    }

    @Test func aResetClearsIt() {
        let stream = AgentStreamText().applying(.toolInput(preview()), turn: 1).applying(.reset, turn: 1)
        #expect(stream.liveWrite == nil)
    }

    @Test func aNewTurnClearsIt() {
        let stream = AgentStreamText().applying(.toolInput(preview()), turn: 1).applying(.text("next"), turn: 2)
        #expect(stream.liveWrite == nil)
    }

    // A live write ends when its turn's streaming ends, whether or not a file ever lands.

    @Test func aWriteThatFailsWithAToolErrorDoesNotLeaveTheCardUp() {
        // Invalid name, or input cut off at max_tokens: the call gets an error result and no fileWritten.
        let streaming = AgentStreamText().applying(.toolInput(preview()), turn: 1)
        let log = [AgentLogEntry(id: 0, kind: .turnUsage(turn: 1, usage: TokenUsage(), costUSD: nil)),
                   AgentLogEntry(id: 1, kind: .toolError(name: "write_file", message: "bad name"))]
        #expect(streaming.settling(afterLog: log[...], phase: .tool(name: "write_file")).liveWrite == nil)
    }

    @Test func nothingNewInTheLogWhileTheModelIsStillTypingKeepsTheCard() {
        let streaming = AgentStreamText().applying(.toolInput(preview()), turn: 1)
        #expect(streaming.settling(afterLog: [][...], phase: .thinking(turn: 1)).liveWrite == preview())
    }

    @Test func aNetworkPauseMidStreamEndsTheCardAndTheRetryDoesNotRevive() {
        let streaming = AgentStreamText().applying(.toolInput(preview()), turn: 1)
        let paused = [AgentLogEntry(id: 0, kind: .pausedForNetwork(detail: "offline"))]
        let afterPause = streaming.settling(afterLog: paused[...], phase: .paused(.network))
        #expect(afterPause.liveWrite == nil)
        // The retry reuses the same turn number and streams text again.
        #expect(afterPause.applying(.text("again"), turn: 1).liveWrite == nil)
    }

    @Test func aPausedPhaseEndsTheCardEvenBeforeAnyLogEntryLands() {
        let streaming = AgentStreamText().applying(.toolInput(preview()), turn: 1)
        #expect(streaming.settling(afterLog: [][...], phase: .paused(.network)).liveWrite == nil)
    }

    @Test func theCardShowsOnlyWhileTheRunnerIsThinking() {
        let streaming = AgentStreamText().applying(.toolInput(preview()), turn: 1)
        #expect(streaming.visible(in: .thinking(turn: 1)).liveWrite == preview())
        for phase in [AgentRunner.Phase.paused(.network), .tool(name: "write_file"), .building, .runningApp, .idle,
                      .finished(.cancelled)] {
            #expect(streaming.visible(in: phase).liveWrite == nil, "\(phase)")
        }
        #expect(streaming.visible(in: .paused(.network)).text == streaming.text)
    }
}

@Suite struct AgentStreamTextLiveChangeTests {
    @Test func theLiveChangeSetsAndClearsWithTheLiveWrite() {
        let live = AgentStreamText().applying(.toolInput(preview()), turn: 1)
            .withLiveChange(LiveWriteChange(added: 2, removed: nil))
        #expect(live.liveChange == LiveWriteChange(added: 2, removed: nil))
        #expect(live.applying(.toolStart(name: "write_file"), turn: 1).liveChange == nil)
        #expect(live.applying(.reset, turn: 1).liveChange == nil)
        #expect(live.visible(in: .tool(name: "x")).liveChange == nil)
    }
}
