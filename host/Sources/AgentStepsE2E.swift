#if DEBUG
import EditRunKit
import Darwin
import Foundation
import UIKit

/// Simulator scenario (`-agent-steps-e2e`): the agent drives the app (P-11) end to end with a `ScriptedBackend`, the real
/// tools, the real `BuildService` and the real check runner (`scripts/sim-agent-steps-e2e.sh`). The stub guest draws
/// `FixtureGuestApp` and answers the steps with the shipping act handler (`osw_act_handle`) and diagnostics
/// (`osw_diag_start`), so only the trigger and the folder scan are stub code. Nothing touches the network or a key.
///
/// Script: write and build a tiny app; `run(seconds: 2, screenshot: true)`; run the flow steps (tap Milk, Done, Remind,
/// shot, back); run the form steps (type Juice, Add, scroll down, Delete all, shot, back to cancel the alert, then a tap
/// whose label is wrong; tapping an alert's own button does nothing in-process, see the P-11 report); `run(seconds: 6)` while the fixture logs and hangs its main thread for 3 s; end the turn. The verdict is
/// `AgentE2EStepsEvidence`. A `shot-driving` marker is dropped the first time the banner shows a step, so the script can
/// capture it. Writes `Documents/agent-steps-e2e/agent-steps-e2e.json`, a copy of the steps' pictures and lists, and
/// finally `DONE`.
@MainActor
final class AgentStepsE2EScenario: ScriptedScenario {
    static let flag = "-agent-steps-e2e"
    static let prompt = "Agent steps e2e grocery list"
    static let timeout: Duration = .seconds(300)
    static let poll: Duration = .milliseconds(250)
    static let bannerSample: Duration = .milliseconds(20)
    /// The fourth `run` (the hang run) launches once the backend has been asked five times.
    static let requestsBeforeHangRun = 5

    struct Result: Codable {
        let pass: Bool
        let reasons: [String]
        let device: String
        let osVersion: String
        let outcome: String?
        let evidence: AgentE2EStepsEvidence
    }

    let openProjectID: UUID? = nil
    var agentDemo: AgentDemoStart? { .run(Self.prompt) }

    private let model: ProjectBuildModel
    private let output: URL
    private let runsRoot: URL
    private var backend: ScriptedBackend?
    private var session: AgentChatSession?
    private var drivingSteps: [Int] = []
    private var drivingUnblocked = 0
    private var setupError: String?

    static func fromLaunchArguments(_ args: [String], store: ProjectStore, documents: URL,
                                    model: ProjectBuildModel) -> AgentStepsE2EScenario? {
        guard args.contains(flag) else { return nil }
        return AgentStepsE2EScenario(store: store, documents: documents, model: model)
    }

    private init(store: ProjectStore, documents: URL, model: ProjectBuildModel) {
        self.model = model
        output = documents.appendingPathComponent("agent-steps-e2e")
        runsRoot = documents.appendingPathComponent("runs")
        let fm = FileManager.default
        try? fm.removeItem(at: output)
        do { try fm.createDirectory(at: output, withIntermediateDirectories: true) } catch { setupError = "\(error)" }
        for stale in store.list().projects where stale.name.hasPrefix("Agent Steps") { try? store.delete(stale.id) }
        if let stub = model.launcher.runtime as? StubGuestRuntime {
            stub.drivesSteps = true
            stub.content = { [unowned self] in
                FixtureGuestApp.controller(hangAfterAppear: (backend?.requests.count ?? 0) == Self.requestsBeforeHangRun)
            }
        } else {
            setupError = "the stub runtime isn't installed"
        }
        Task { await self.sampleBanner() }
        Task { await self.finish() }
    }

    lazy var kit: AgentKit = AgentKit(
        makeBackend: { [unowned self] _, _ in
            let scripted = ScriptedBackend(Script.steps)
            backend = scripted
            return scripted
        },
        makeBuilder: { [unowned self] in AgentBuildAdapter(model: model) },
        launch: { [unowned self] in await model.launchLastBuild() },
        runsRoot: runsRoot,
        makeAppRunner: AgentKit.appRunner(model: model),
        chatCreated: { [unowned self] in session = $0 })

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    /// Records the banner's step and whether it blocked touches, for as long as the scenario runs.
    private func sampleBanner() async {
        let deadline = ContinuousClock.now + Self.timeout
        while ContinuousClock.now < deadline {
            if let check = model.launcher.agentCheck, case .driving(let step, _) = check.phase {
                if drivingSteps.isEmpty {
                    FileManager.default.createFile(atPath: output.appendingPathComponent("shot-driving").path, contents: Data())
                }
                if drivingSteps.last != step { drivingSteps.append(step) }
                if !check.blocksTouches { drivingUnblocked += 1 }
            }
            try? await Task.sleep(for: Self.bannerSample)
        }
    }

    // MARK: Finishing

    private func finish() async {
        let deadline = ContinuousClock.now + Self.timeout
        // The request is over once the chat has kept it and the final check has come and gone.
        while ContinuousClock.now < deadline, session?.chat.thread?.requests.first == nil || model.launcher.agentCheck != nil {
            try? await Task.sleep(for: Self.poll)
        }
        let request = session?.chat.thread?.requests.first
        let requests = (backend?.requests ?? []).map(\.messages)
        let evidence = AgentE2EStepsEvidence(
            launch: AgentE2EStepsEvidence.call(requests: requests, toolUseID: Script.launchID),
            flow: AgentE2EStepsEvidence.call(requests: requests, toolUseID: Script.flowID),
            form: AgentE2EStepsEvidence.call(requests: requests, toolUseID: Script.formID),
            hang: AgentE2EStepsEvidence.call(requests: requests, toolUseID: Script.hangID),
            feedStepCounts: (request?.log ?? []).compactMap { entry in
                if case .ranApp(_, _, _, _, _, let steps, _, _, _, _) = entry.kind { steps?.count ?? 0 } else { nil }
            },
            drivingSteps: drivingSteps, drivingUnblockedSamples: drivingUnblocked,
            accessibilityLaunches: (model.launcher.runtime as? StubGuestRuntime)?.accessibilityLaunches ?? [],
            diagnosticsLaunches: (model.launcher.runtime as? StubGuestRuntime)?.diagnosticsLaunches ?? [])
        let reasons = (setupError.map { [$0] } ?? []) + (request == nil ? ["the request never finished"] : []) + evidence.reasons
        let result = Result(pass: reasons.isEmpty, reasons: reasons, device: UIDevice.current.model,
                            osVersion: ProcessInfo.processInfo.operatingSystemVersionString, outcome: request?.outcome,
                            evidence: evidence)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(result).write(to: output.appendingPathComponent("agent-steps-e2e.json"))
        copyStepFiles()
        try? await Task.sleep(for: UIDemo.settle)
        FileManager.default.createFile(atPath: output.appendingPathComponent("DONE").path, contents: Data())
    }

    /// The newest agent run's `app-run-*` folders, for looking at the pictures and lists by hand.
    private func copyStepFiles() {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: runsRoot, includingPropertiesForKeys: nil)) ?? []
        guard let latest = folders.filter({ $0.lastPathComponent.contains("-agent-") })
            .max(by: { $0.lastPathComponent < $1.lastPathComponent }) else { return }
        try? fm.copyItem(at: latest, to: output.appendingPathComponent("run"))
    }
}

/// The scripted agent: build, look, drive the flow, drive the form, watch a hang, end the turn.
private enum Script {
    static let launchID = "r1", flowID = "r2", formID = "r3", hangID = "r4"

    static let appSwift = """
    import SwiftUI

    @main
    struct GroceriesApp: App {
        var body: some Scene {
            WindowGroup { Text("Groceries") }
        }
    }
    """

    static let flowSteps = """
    [{"op":"tap","id":0,"label":"Milk"},{"op":"tap","id":0,"label":"Done"},{"op":"tap","id":0,"label":"Remind"},\
    {"op":"shot"},{"op":"back"}]
    """

    static let formSteps = """
    [{"op":"type","id":0,"label":"New item","text":"Juice","clear":true},{"op":"tap","id":0,"label":"Add"},\
    {"op":"scroll","dir":"down"},{"op":"tap","id":0,"label":"Delete all"},{"op":"shot"},\
    {"op":"tap","id":2,"label":"Cancel"},{"op":"tap","id":3,"label":"Nope"}]
    """

    static let steps: [ScriptedBackend.Step] = [
        turn([write("w1", "App.swift", appSwift), build("b1")]),
        turn([call(launchID, "run", #"{"seconds":2,"screenshot":true}"#)]),
        turn([call(flowID, "run", #"{"seconds":2,"steps":\#(flowSteps)}"#)]),
        turn([call(formID, "run", #"{"seconds":2,"steps":\#(formSteps)}"#)]),
        turn([call(hangID, "run", #"{"seconds":6}"#)]),
        .turn(AgentTurn(content: [.text("Done: the list works.")], stopReason: .endTurn,
                        usage: TokenUsage(input: 3_700, output: 24, cacheRead: 2_400), servedModel: DemoModelID.opus)),
    ]

    private static func turn(_ content: [ContentBlock]) -> ScriptedBackend.Step {
        .turn(AgentTurn(content: content, stopReason: .toolUse, usage: TokenUsage(input: 2_000, output: 200, cacheRead: 2_400),
                        servedModel: DemoModelID.opus))
    }

    private static func write(_ id: String, _ name: String, _ contents: String) -> ContentBlock {
        let input = JSONValue.object(["name": .string(name), "contents": .string(contents)])
        return .toolUse(id: id, name: "write_file", input: input, rawInput: input.serialized())
    }

    private static func build(_ id: String) -> ContentBlock {
        .toolUse(id: id, name: "build", input: JSONValue.object([JSONValue.Member]()), rawInput: "{}")
    }

    private static func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
        .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
    }
}
#endif
