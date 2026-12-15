import Foundation
import Testing
@testable import EditRunKit

private func row(_ kind: AgentLogEntry.Kind) -> AgentLogRow? {
    AgentLogPresentation.rows(from: [AgentLogEntry(id: 0, kind: kind)], phase: .idle).first
}

private func ref(_ n: Int) -> ScreenshotRef {
    ScreenshotRef(run: "app-run-2", file: "x/app-run-2/step-\(n).jpg", bytes: 900, width: 4, height: 3, screen: nil)
}

private func ran(steps: [AgentStepLine]? = nil, screenshots: [ScreenshotRef] = [], hangMs: Int? = nil,
                 peakBytes: Int? = nil) -> AgentLogEntry.Kind {
    .ranApp(outcome: .running, ranForMs: 5000, final: false, screenshot: screenshots.first, shot: nil, steps: steps,
            extraScreenshots: screenshots.count > 1 ? Array(screenshots.dropFirst()) : nil, hangMs: hangMs, peakBytes: peakBytes)
}

@Suite struct AgentRunStepsFeedTests {
    @Test func eachStepReadsAsWhatTheAgentDid() {
        let steps: [AgentRunStep] = [
            .tap(id: 1, label: "Add"), .scroll(id: nil, label: nil, direction: .down),
            .type(id: 4, label: "New item", text: "Juice", clear: true), .type(id: 4, label: nil, text: "Oat", clear: false),
            .back, .wait(ms: 500), .shot,
        ]
        let lines = row(ran(steps: steps.map { AgentStepLine(step: $0, status: .ok) }))?.stepLines
        #expect(lines?.map(\.text) == ["Tapped Add", "Scrolled down", "Typed \u{201C}Juice\u{201D} in New item",
                                       "Typed \u{201C}Oat\u{201D}", "Went back", "Waited 0.5 s", "Took a screenshot"])
        #expect(lines?.allSatisfy { !$0.isProblem } == true)
    }

    @Test func longTypedTextIsCut() {
        let text = String(repeating: "a", count: 30)
        let line = row(ran(steps: [AgentStepLine(step: .type(id: 1, label: nil, text: text, clear: false), status: .ok)]))?.stepLines.first
        #expect(line?.text == "Typed \u{201C}\(String(repeating: "a", count: 24))\u{2026}\u{201D}")
    }

    @Test(arguments: [(AgentStepStatus.stale, "Tapped Add \u{2014} label changed"), (.notFound, "Tapped Add \u{2014} not found"),
                      (.noEffect, "Tapped Add \u{2014} no change"), (.timeout, "Tapped Add \u{2014} no answer"),
                      (.noAnswer, "Tapped Add \u{2014} no answer")])
    func aStepThatDidNotWorkSaysWhy(status: AgentStepStatus, text: String) {
        let line = row(ran(steps: [AgentStepLine(step: .tap(id: 1, label: "Add"), status: status)]))?.stepLines.first
        #expect(line == AgentStepSubLine(text: text, isProblem: true))
    }

    @Test func stepsThatNeverRanAreOneSkippedLine() {
        let steps = [AgentStepLine(step: .back, status: .timeout), AgentStepLine(step: .back, status: .notRun),
                     AgentStepLine(step: .shot, status: .notRun)]
        #expect(row(ran(steps: steps))?.stepLines.map(\.text) == ["Went back \u{2014} no answer", "Skipped 2 steps"])
        let one = [AgentStepLine(step: .back, status: .notRun)]
        #expect(row(ran(steps: one))?.stepLines.map(\.text) == ["Skipped 1 step"])
    }

    @Test func aHangOrABigMemoryPeakIsNoted() {
        #expect(row(ran(hangMs: 2_400, peakBytes: 180 * 1_048_576))?.notes == ["Hang 2.4 s", "Peak 180 MB"])
        // Below 100 MB the peak isn't worth a note; no hang means no hang note.
        #expect(row(ran(hangMs: nil, peakBytes: 99 * 1_048_576))?.notes == [])
    }

    @Test func everyPictureOfTheRunIsAThumbnail() {
        #expect(row(ran(screenshots: [ref(1), ref(2), ref(3)]))?.screenshots == [ref(1), ref(2), ref(3)])
        #expect(row(ran(screenshots: [ref(1)]))?.screenshots == [ref(1)])
    }

    @Test func anOldRunRowIsUnchanged() throws {
        let old = #"{"id":3,"kind":{"ranApp":{"outcome":"running","ranForMs":5000,"final":false}}}"#
        let entry = try JSONDecoder().decode(AgentLogEntry.self, from: Data(old.utf8))
        let shown = try #require(AgentLogPresentation.rows(from: [entry], phase: .idle).first)
        #expect(shown.stepLines.isEmpty && shown.notes.isEmpty && shown.screenshots.isEmpty)
        #expect(shown.title == "Ran the app: running" || shown.title.hasPrefix("Ran the app"))
    }

    @Test func aRunWithStepsSurvivesTheThread() throws {
        let kind = ran(steps: [AgentStepLine(step: .tap(id: 1, label: "Add"), status: .stale)], screenshots: [ref(1), ref(2)],
                       hangMs: 2_400, peakBytes: 5)
        let data = try JSONEncoder().encode(AgentLogEntry(id: 1, kind: kind))
        #expect(try JSONDecoder().decode(AgentLogEntry.self, from: data).kind == kind)
    }
}
