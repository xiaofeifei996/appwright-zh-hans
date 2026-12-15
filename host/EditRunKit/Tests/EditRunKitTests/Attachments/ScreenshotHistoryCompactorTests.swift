import Testing
@testable import EditRunKit

@Suite struct ScreenshotHistoryCompactorTests {
    private func ref(_ n: Int) -> ScreenshotRef {
        ScreenshotRef(run: "app-run-\(n)", file: "x/app-run-\(n)/shot.jpg", bytes: 1, width: 4, height: 3, screen: "Screen (4×3 pt):\nno elements found")
    }
    private func shotResult(_ n: Int) -> AgentMessage {
        AgentMessage(role: .user, content: [.toolResult(toolUseID: "r\(n)", text: "outcome: running", isError: false, screenshots: [ref(n)])])
    }
    private func stubbed(_ n: Int) -> AgentMessage {
        AgentMessage(role: .user, content: [.toolResult(toolUseID: "r\(n)", text: "outcome: running\n" + ScreenshotHistoryCompactor.stub, isError: false)])
    }
    private let call = AgentMessage(role: .assistant, content: [.text("run")])

    /// Request 1 is indices 0...2 with one screenshot; request 2 starts at index 3 and takes five.
    private func thread() -> [AgentMessage] {
        [AgentMessage(role: .user, content: [.text("first")]), call, shotResult(1),
         AgentMessage(role: .user, content: [.text("second")])]
        + (2...6).flatMap { [call, shotResult($0)] }
    }

    @Test func screenshotsFromEarlierRequestsAreStubbed() {
        let out = ScreenshotHistoryCompactor.compact(thread(), before: 3)
        #expect(out[2] == stubbed(1))
    }

    @Test func theStubReplacesTheScreenBlockAndTheImageTogether() {
        guard case .toolResult(_, let text, _, _, let screenshots) = ScreenshotHistoryCompactor.compact(thread(), before: 3)[2].content[0]
        else { Issue.record("shape"); return }
        #expect(screenshots.isEmpty)
        #expect(!text.contains("Screen ("))
        #expect(text.hasSuffix("[Screenshot from an earlier run; run again with screenshot: true to see the current screen.]"))
    }

    @Test func withinTheCurrentRequestOnlyTheLastThreeStay() {
        let out = ScreenshotHistoryCompactor.compact(thread(), before: 3)
        let kept = out.flatMap(\.content).compactMap { block -> String? in
            if case .toolResult(let id, _, _, _, let shots) = block, let shot = shots.first { id + ":" + shot.run } else { nil }
        }
        #expect(kept == ["r4:app-run-4", "r5:app-run-5", "r6:app-run-6"])
    }

    @Test func keepLastIsInjectable() {
        let out = ScreenshotHistoryCompactor.compact(thread(), before: 3, keepLast: 1)
        #expect(out.last == thread().last)
        #expect(out[out.count - 3] == stubbed(5))
    }

    @Test func compactingTwiceGivesTheSameMessages() {
        let once = ScreenshotHistoryCompactor.compact(thread(), before: 3)
        #expect(ScreenshotHistoryCompactor.compact(once, before: 3) == once)
    }

    @Test func aThreadWithoutScreenshotsIsUnchanged() {
        let plain = [AgentMessage(role: .user, content: [.text("hi")]), AgentMessage(role: .assistant, content: [.text("yo")])]
        #expect(ScreenshotHistoryCompactor.compact(plain, before: 1) == plain)
    }

    @Test func theFirstRequestKeepsItsLastThree() {
        let out = ScreenshotHistoryCompactor.compact(thread(), before: 0)
        let kept = out.flatMap(\.content).filter { if case .toolResult(_, _, _, _, let s) = $0 { !s.isEmpty } else { false } }
        #expect(kept.count == 3)
    }

    @Test func imagesAreCountedOneByOneAcrossResultsThatCarrySeveral() {
        let several = [AgentMessage(role: .user, content: [.text("go")]), call,
                       AgentMessage(role: .user, content: [.toolResult(toolUseID: "r1", text: "t", isError: false,
                                                                       screenshots: [ref(1), ref(2), ref(3)])]),
                       call,
                       AgentMessage(role: .user, content: [.toolResult(toolUseID: "r2", text: "t", isError: false,
                                                                       screenshots: [ref(4), ref(5)])])]
        let out = ScreenshotHistoryCompactor.compact(several, before: 0)
        #expect(out[4] == several[4])   // both of the last result's images stay
        guard case .toolResult(_, let text, _, _, let kept) = out[2].content[0] else { Issue.record("shape"); return }
        #expect(kept == [ref(3)])         // with the first result's last one: three in all
        #expect(text.hasSuffix(ScreenshotHistoryCompactor.stub))
    }
}
