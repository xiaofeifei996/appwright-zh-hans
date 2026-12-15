import Foundation
import Testing
@testable import EditRunKit

private typealias Call = AgentE2EStepsEvidence.Call

private func steps(_ blocks: [(String, String)]) -> String {
    (["ran for 2.0 s", "steps:"] + blocks.map { "\($0.0)\nScreen (393×852 pt):\n\($0.1)" }).joined(separator: "\n")
}

private let launch = Call(text: "running\nScreen (393×852 pt):\n[0] Text \"Groceries\" (16,59 361×41)\n[4] Button \"Milk\" (16,200 361×44)", images: 1)
private let flow = Call(text: steps([
    ("step 1 tap [0] \"Milk\": ok", "[2] Toggle \"Done\" = \"0\" (16,100 361×44)\n[3] Toggle \"Remind\" = \"0\" (300,150 51×31)"),
    ("step 2 tap [0] \"Done\": ok", "[2] Toggle \"Done\" = \"1\" (16,100 361×44)\n[3] Toggle \"Remind\" = \"0\" (300,150 51×31)"),
    ("step 3 tap [0] \"Remind\": ok", "[2] Toggle \"Done\" = \"1\" (16,100 361×44)\n[3] Toggle \"Remind\" = \"1\" (300,150 51×31)"),
    ("step 4 shot: ok", "[2] Toggle \"Done\" = \"1\" (16,100 361×44)"),
    ("step 5 back: ok", "[4] Button \"Milk\" (16,200 361×44)"),
]), images: 2)
private let form = Call(text: steps([
    ("step 1 type \"Juice\" into [0] \"New item\" (cleared first): ok", "[1] TextField \"New item\" = \"Juice\" (16,100 361×44)"),
    ("step 2 tap [0] \"Add\": ok", "[4] Button \"Juice\" (16,200 361×44)"),
    ("step 3 scroll down: ok", "[9] Button \"Item 9\" (16,200 361×44)"),
    ("step 4 tap [0] \"Delete all\": ok", "[0] Text \"Delete all?\" (60,380 273×22)\n[1] Button \"Delete\" (60,420 136×44)\n[2] Button \"Cancel\" (197,420 136×44)"),
    ("step 5 shot: ok", "[0] Text \"Delete all?\" (60,380 273×22)"),
    ("step 6 tap [0] \"Cancel\": ok", "[4] Button \"Milk\" (16,200 361×44)"),
    ("step 7 tap [3] \"Nope\": stale: the element at that id has another label now", "[4] Button \"Milk\" (16,200 361×44)"),
]), images: 2)
private let hang = Call(text: "running\nLogs: 1 entries (showing 1)\n12:00:00.000 info [fixture.todo/app] fixture launched\nhangs: 1, longest 3.0 s", images: 0)

private func evidence(launch: Call? = launch, flow: Call? = flow, form: Call? = form, hang: Call? = hang,
                      feed: [Int] = [5, 7], driving: [Int] = [1, 2, 3], unblocked: Int = 0,
                      accessibility: [Bool] = [true, true, true, false, false],
                      diagnostics: [Bool] = [true, true, true, true, false]) -> AgentE2EStepsEvidence {
    AgentE2EStepsEvidence(launch: launch, flow: flow, form: form, hang: hang, feedStepCounts: feed,
                          drivingSteps: driving, drivingUnblockedSamples: unblocked, accessibilityLaunches: accessibility,
                          diagnosticsLaunches: diagnostics)
}

@Suite struct AgentE2EStepsEvidenceTests {
    @Test func aGoodRunHasNoReasons() {
        #expect(evidence().reasons == [])
    }

    @Test func theLaunchListMustNumberItsElements() {
        let plain = Call(text: "running\nScreen (393×852 pt):\nText \"Groceries\" (16,59 361×41)", images: 1)
        #expect(evidence(launch: plain).reasons.contains { $0.contains("ids") })
        #expect(evidence(launch: nil).reasons.contains { $0.contains("launch") })
    }

    @Test func everyFlowStepMustBeOkAndTheTogglesMustFlip() {
        let failed = Call(text: flow.text.replacingOccurrences(of: "step 2 tap [0] \"Done\": ok", with: "step 2 tap [0] \"Done\": no effect"), images: 2)
        #expect(evidence(flow: failed).reasons.contains { $0.contains("step 2") })
        let stuck = Call(text: flow.text.replacingOccurrences(of: "Toggle \"Remind\" = \"1\"", with: "Toggle \"Remind\" = \"0\""), images: 2)
        #expect(evidence(flow: stuck).reasons.contains { $0.contains("Remind") })
        #expect(evidence(flow: Call(text: flow.text, images: 1)).reasons.contains { $0.contains("images") })
    }

    @Test func theAlertMustHideTheScreenBehindItAndTheLastStepMustMiss() {
        let leaky = Call(text: form.text.replacingOccurrences(of: "[2] Button \"Cancel\" (197,420 136×44)",
                                                              with: "[2] Button \"Cancel\" (197,420 136×44)\n[5] Button \"Milk\" (16,200 361×44)"), images: 2)
        #expect(evidence(form: leaky).reasons.contains { $0.contains("alert") })
        let hit = Call(text: form.text.replacingOccurrences(of: ": stale: the element at that id has another label now", with: ": ok"), images: 2)
        #expect(evidence(form: hit).reasons.contains { $0.contains("last step") })
    }

    /// Alert buttons are a device-only unknown (the plan's list): the simulator's in-process stub can't press them, so
    /// the Cancel step's status is reported, not asserted. The steps before it still must be ok.
    @Test func theAlertCancelStepMayDoNothingButTheStepsBeforeItMayNot() {
        let ignored = Call(text: form.text.replacingOccurrences(of: "step 6 tap [0] \"Cancel\": ok", with: "step 6 tap [0] \"Cancel\": no effect"), images: 2)
        #expect(evidence(form: ignored).reasons == [])
        let failed = Call(text: form.text.replacingOccurrences(of: "step 4 tap [0] \"Delete all\": ok", with: "step 4 tap [0] \"Delete all\": no effect"), images: 2)
        #expect(evidence(form: failed).reasons.contains { $0.contains("step 4") })
        // Done or not, the agent must hear which: anything but ok or no effect would send it the wrong way.
        let misled = Call(text: form.text.replacingOccurrences(of: "step 6 tap [0] \"Cancel\": ok", with: "step 6 tap [0] \"Cancel\": not found"), images: 2)
        #expect(evidence(form: misled).reasons.contains { $0.contains("step 6") })
    }

    /// Accessibility goes on only for the runs that read elements: the screenshot run and the two steps runs, not the
    /// plain run that watches for a hang, nor the user's launch after the request.
    @Test func onlyTheRunsThatReadElementsAskForAccessibility() {
        #expect(evidence(accessibility: [true, true, true, false, true]).reasons.contains { $0.contains("accessibility") })
        #expect(evidence(accessibility: [true, true, true, true, false]).reasons.contains { $0.contains("accessibility") })
        #expect(evidence(accessibility: [false, true, true, false, false]).reasons.contains { $0.contains("accessibility") })
        #expect(evidence(accessibility: [true, true, true, false]).reasons.contains { $0.contains("accessibility") })
    }

    /// Logs, hangs and memory are watched in every agent check, never in the user's own launch after the request.
    @Test func diagnosticsRunInEveryCheckAndNeverInTheUsersLaunch() {
        #expect(evidence(diagnostics: [true, true, true, true, true]).reasons.contains { $0.contains("diagnostics") })
        #expect(evidence(diagnostics: [true, true, true, false, false]).reasons.contains { $0.contains("diagnostics") })
        #expect(evidence().reasons == [])
    }

    @Test func theHangRunMustLogTheFixtureAndAHangOfAtLeastTwoAndAHalfSeconds() {
        let short = Call(text: hang.text.replacingOccurrences(of: "longest 3.0 s", with: "longest 2.2 s"), images: 0)
        #expect(evidence(hang: short).reasons.contains { $0.contains("hang") })
        let quiet = Call(text: "running\nLogs: 0 entries\nhangs: 1, longest 3.0 s", images: 0)
        #expect(evidence(hang: quiet).reasons.contains { $0.contains("fixture launched") })
    }

    @Test func theFeedAndBannerMustShowTheSteps() {
        #expect(evidence(feed: [5]).reasons.contains { $0.contains("feed") })
        #expect(evidence(driving: []).reasons.contains { $0.contains("banner") })
        #expect(evidence(unblocked: 2).reasons.contains { $0.contains("touches") })
    }

    @Test func theCallIsReadFromWhatTheBackendWasSent() {
        let result = JSONValue.object(["type": .string("tool_result"), "tool_use_id": .string("r2"), "content": .array([
            .object(["type": .string("text"), "text": .string("ran")]),
            .object(["type": .string("image"), "source": .object([:])]),
            .object(["type": .string("text"), "text": .string("Screen (1×1 pt):")]),
            .object(["type": .string("image"), "source": .object([:])]),
        ])])
        let call = AgentE2EStepsEvidence.call(requests: [[AgentMessage(role: .user, content: [.opaque(result)])]], toolUseID: "r2")
        #expect(call == Call(text: "ran\nScreen (1×1 pt):", images: 2))
        #expect(AgentE2EStepsEvidence.call(requests: [], toolUseID: "r2") == nil)
        // A result without images is sent as a plain tool result.
        let plain = ContentBlock.toolResult(toolUseID: "r4", text: "running", isError: false)
        #expect(AgentE2EStepsEvidence.call(requests: [[AgentMessage(role: .user, content: [plain])]], toolUseID: "r4")
            == Call(text: "running", images: 0))
    }
}
