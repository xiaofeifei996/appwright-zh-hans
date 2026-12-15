import Foundation
import Testing
@testable import EditRunKit

@Suite struct AgentRunStepsTextTests {
    private let tree = "screen 393x852\n[0] Button \"Add\" 20,700,353,44 control"

    @Test(arguments: AgentStepStatus.allCases)
    func everyStatusReadsInTheStepLine(status: AgentStepStatus) {
        let report = AgentAppRunReport(outcome: .running, ranForMs: 5000,
                                       steps: [AgentStepResult(step: .tap(id: 0, label: "Add"), status: status, tree: tree)])
        let text = AgentAppRunResultText.text(report)
        #expect(text.contains("steps:\nstep 1 tap [0] \"Add\": \(status.resultText)\nScreen (393×852 pt):\n[0] Button \"Add\" (20,700 353×44)"))
    }

    @Test func statusTextsSayWhatToDo() {
        #expect(AgentStepStatus.ok.resultText == "ok")
        #expect(AgentStepStatus.stale.resultText.contains("Read the latest list"))
        #expect(AgentStepStatus.noEffect.resultText.hasPrefix("no effect"))
        #expect(AgentStepStatus.timeout.resultText.contains("not run"))
    }

    @Test func eachStepIsNamedAsTheModelWroteIt() {
        #expect(AgentRunStep.scroll(id: nil, label: nil, direction: .down).summary == "scroll down")
        #expect(AgentRunStep.scroll(id: 7, label: "List", direction: .up).summary == "scroll up in [7] \"List\"")
        #expect(AgentRunStep.type(id: 4, label: "New item", text: "Juice", clear: true).summary
            == "type \"Juice\" into [4] \"New item\" (cleared first)")
        #expect(AgentRunStep.wait(ms: 500).summary == "wait 500 ms")
    }

    @Test func theScreenAfterTheStepsIsShownOnlyWhenItChanged() {
        let other = "screen 393x852\n[0] Text \"Detail\" 0,0,10,10\n[1] Button \"Back\" 0,20,10,10"
        let steps = [AgentStepResult(step: .back, status: .ok, tree: tree)]
        let same = AgentAppRunResultText.text(AgentAppRunReport(outcome: .running, steps: steps, finalTree: tree))
        #expect(same.hasSuffix("after the steps: same screen as step 1"))
        let changed = AgentAppRunResultText.text(AgentAppRunReport(outcome: .running, steps: steps, finalTree: other))
        #expect(changed.hasSuffix("after the steps:\nScreen (393×852 pt):\n[0] Text \"Detail\" (0,0 10×10)\n[1] Button \"Back\" (0,20 10×10)"))
    }

    /// A list the model already read isn't printed again: the step names the step that printed it.
    @Test func anUnchangedListNamesTheStepThatPrintedIt() {
        let detail = "screen 393x852\n[0] Text \"Detail\" 0,0,10,10\n[1] Button \"Back\" 0,20,10,10"
        let steps = [AgentStepResult(step: .tap(id: 0, label: "Add"), status: .ok, tree: tree),
                     AgentStepResult(step: .shot, status: .ok, tree: tree),
                     AgentStepResult(step: .tap(id: 0, label: "Add"), status: .ok, tree: detail),
                     AgentStepResult(step: .back, status: .noEffect, tree: detail)]
        let text = AgentAppRunResultText.text(AgentAppRunReport(outcome: .running, steps: steps, finalTree: detail))
        #expect(text.contains("step 2 shot: ok\nsame screen as step 1\nstep 3"))
        #expect(text.contains("step 4 back: \(AgentStepStatus.noEffect.resultText)\nsame screen as step 3\nafter the steps: same screen as step 3"))
        #expect(text.components(separatedBy: "[0] Text \"Detail\"").count == 2)   // printed once
    }

    @Test func aRunWithoutStepsHasNoStepsSection() {
        #expect(!AgentAppRunResultText.text(AgentAppRunReport(outcome: .running)).contains("steps:"))
    }

    @Test func theLogsTailAndItsCapAppearInTheRunText() throws {
        let lines = (1...41).map { "12:00:00.000 info [fixture.todo/app] line \($0)" }.joined(separator: "\n")
        let diagnostics = try #require(GuestDiagnostics.parse(oslog: Data(lines.utf8), hangs: nil, memory: nil))
        let text = AgentAppRunResultText.text(AgentAppRunReport(outcome: .running, logTail: "ready", diagnostics: diagnostics))
        #expect(text.contains("ready\nLogs: 41 entries (showing 40)\n"))
        #expect(!text.contains("line 1\n") && text.hasSuffix("line 41"))
    }
}
