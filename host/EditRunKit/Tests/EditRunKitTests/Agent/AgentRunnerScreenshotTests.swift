import Testing
import Foundation
@testable import EditRunKit

private final class StubBuilder: AgentBuilding, @unchecked Sendable {
    func build(projectID: UUID) async -> AgentBuildResult { .succeeded }
}

@MainActor
private final class ShotProbe {
    var reports: [AgentAppRunReport]
    private(set) var requests: [AgentAppRunRequest] = []
    init(_ reports: [AgentAppRunReport]) { self.reports = reports }
    var handler: AgentRunHandler {
        { [self] request in
            requests.append(request)
            return reports.isEmpty ? AgentAppRunReport(outcome: .running, ranForMs: 5000) : reports.removeFirst()
        }
    }
}

private func captured(_ run: String = "app-run-1", blank: Bool = false) -> CapturedShot {
    CapturedShot(run: run, file: "ts-agent-T/\(run)/shot.jpg", bytes: 1_234, width: 393, height: 852, blank: blank,
                 tree: "screen 393x852\nText \"Hi\" 0,0,10,10")
}
private func report(shot: CapturedShot? = nil) -> AgentAppRunReport {
    AgentAppRunReport(outcome: .running, ranForMs: 5000, logTail: "ready", shot: shot)
}
private func call(_ id: String, _ name: String, _ json: String) -> ContentBlock {
    .toolUse(id: id, name: name, input: try? JSONValue.parse(json), rawInput: json)
}
private func tools(_ blocks: ContentBlock...) -> ScriptedBackend.Step {
    .turn(AgentTurn(content: blocks, stopReason: .toolUse, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
}
private let done: ScriptedBackend.Step =
    .turn(AgentTurn(content: [.text("Done.")], stopReason: .endTurn, usage: TokenUsage(), servedModel: "claude-opus-5-5"))
private let buildSteps = [tools(call("w", "write_file", #"{"name":"ContentView.swift","contents":"struct X {}"}"#),
                                call("b", "build", "{}"))]
private func shotRun(_ id: String) -> ScriptedBackend.Step { tools(call(id, "run", #"{"screenshot":true}"#)) }

private struct FakeShotStore: ScreenshotStore {
    func read(_ ref: ScreenshotRef) -> Data? { Data("JPEG-\(ref.run)".utf8) }
}

@MainActor
private func makeRunner(_ steps: [ScriptedBackend.Step], probe: ShotProbe, caps: AgentRunner.Caps = .init(maxRuns: 10),
                        backend: ScriptedBackend? = nil, requestStart: Int = 0) throws -> AgentRunner {
    let store = ProjectStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("ShotTests-\(UUID().uuidString)"))
    let project = try store.create(name: "T")
    let executor = ProjectToolExecutor(store: store, projectID: project.id, builder: StubBuilder(), isKnownSymbol: { _ in true })
    return AgentRunner(backend: backend ?? ScriptedBackend(steps), executor: executor, model: .opus, caps: caps,
                       runApp: probe.handler, requestStart: requestStart, screenshots: ScreenshotExpander(store: FakeShotStore()))
}

/// Image blocks inside the `tool_result`s of an API copy.
private func imageBlocks(in messages: [AgentMessage]) -> Int {
    messages.flatMap(\.content).reduce(0) { count, block in
        guard case .opaque(let json) = block, case .array(let parts)? = json["content"] else { return count }
        return count + parts.filter { $0["type"]?.stringValue == "image" }.count
    }
}

/// The `run` results the runner kept, in order.
@MainActor private func runResults(_ runner: AgentRunner) -> [(text: String, screenshot: ScreenshotRef?)] {
    runner.messages.flatMap(\.content).compactMap { block in
        if case .toolResult(let id, let text, _, _, let shots) = block, id.hasPrefix("r") { (text, shots.first) } else { nil }
    }
}

@MainActor @Suite struct AgentRunnerScreenshotTests {
    @Test func theFlagReachesTheHandlerAndDefaultsToOff() async throws {
        let probe = ShotProbe([report(shot: captured()), report()])
        let runner = try makeRunner(buildSteps + [shotRun("r1"), tools(call("r2", "run", "{}")), done, done], probe: probe)
        await runner.run(prompt: "x")
        #expect(probe.requests.map(\.screenshot) == [true, false])
    }

    @Test func aCapturedShotBecomesAToolResultThatCarriesTheRefAndTheLogRow() async throws {
        let probe = ShotProbe([report(shot: captured())])
        let runner = try makeRunner(buildSteps + [shotRun("r1"), done, done], probe: probe)
        await runner.run(prompt: "x")
        let result = try #require(runResults(runner).first)
        let ref = try #require(result.screenshot)
        #expect(ref.run == "app-run-1" && ref.screen?.hasPrefix("Screen (393×852 pt):") == true)
        #expect(result.text.hasPrefix("outcome: running"))
        let row = runner.log.compactMap { entry -> ScreenshotRef? in
            if case .ranApp(_, _, _, let screenshot, _, _, _, _, _, _) = entry.kind { screenshot } else { nil }
        }
        #expect(row == [ref])
    }

    @Test func aBlankShotSendsNoRefButIsRecorded() async throws {
        let probe = ShotProbe([report(shot: captured(blank: true))])
        let runner = try makeRunner(buildSteps + [shotRun("r1"), done, done], probe: probe)
        await runner.run(prompt: "x")
        let result = try #require(runResults(runner).first)
        #expect(result.screenshot == nil)
        #expect(result.text.contains(ScreenshotResult.blank))
        #expect(ScreenshotRecord.records(in: runner.log) == [ScreenshotRecord(runId: "app-run-1", bytes: 1_234, blank: true)])
    }

    @Test func aMissingShotSaysTheAppExited() async throws {
        let probe = ShotProbe([report(shot: nil)])
        let runner = try makeRunner(buildSteps + [shotRun("r1"), done, done], probe: probe)
        await runner.run(prompt: "x")
        let result = try #require(runResults(runner).first)
        #expect(result.screenshot == nil)
        #expect(result.text.hasSuffix(ScreenshotResult.missing))
        #expect(ScreenshotRecord.records(in: runner.log) == nil)
    }

    @Test func theSeventhScreenshotGetsTheCapTextAndTheHandlerIsToldNotToCapture() async throws {
        let probe = ShotProbe((1...7).map { report(shot: captured("app-run-\($0)")) })
        let runner = try makeRunner(buildSteps + (1...7).map { shotRun("r\($0)") } + [done, done],
                                    probe: probe, caps: .init(maxRuns: 10, maxScreenshots: 6))
        await runner.run(prompt: "x")
        #expect(probe.requests.map(\.screenshot) == Array(repeating: true, count: 6) + [false])
        let seventh = try #require(runResults(runner).last)
        #expect(seventh.screenshot == nil)
        #expect(seventh.text.hasSuffix(ScreenshotResult.limitReached(6)))
    }

    @Test func aRunThatNeverAskedForAShotIsUntouched() async throws {
        let probe = ShotProbe([report()])
        let runner = try makeRunner(buildSteps + [tools(call("r1", "run", "{}")), done, done], probe: probe)
        await runner.run(prompt: "x")
        let result = try #require(runResults(runner).first)
        #expect(result.screenshot == nil)
        #expect(!result.text.contains("screenshot") && !result.text.contains("Screenshot"))
    }

    @Test func theAPICopyCarriesTheImageAndNoMoreThanThreeOfFive() async throws {
        let probe = ShotProbe((1...5).map { report(shot: captured("app-run-\($0)")) })
        let backend = ScriptedBackend(buildSteps + (1...5).map { shotRun("r\($0)") } + [done, done])
        let runner = try makeRunner([], probe: probe, backend: backend)
        await runner.run(prompt: "x")
        let counts = backend.requests.map { imageBlocks(in: $0.messages) }
        #expect(counts.last == 3)
        #expect(counts.max() == 3)
        #expect(counts[2] == 1, "the first screenshot is visible on the very next call")
        // The stored thread still holds all five references.
        #expect(runResults(runner).compactMap(\.screenshot).count == 5)
    }

    // MARK: P-11 runs with steps

    private func stepShot(_ label: String, run: String = "app-run-1") -> CapturedShot {
        CapturedShot(run: run, file: "ts-agent-T/\(run)/\(label.replacingOccurrences(of: " ", with: "-")).jpg", bytes: 900,
                     width: 393, height: 852, blank: false, tree: "screen 393x852\n[0] Text \"Hi\" 0,0,10,10", label: label)
    }

    private func stepsReport(_ labels: [String], run: String = "app-run-1") -> AgentAppRunReport {
        AgentAppRunReport(outcome: .running, ranForMs: 5000, logTail: "ready",
                          steps: [AgentStepResult(step: .shot, status: .ok, tree: "screen 393x852\n[0] Text \"Hi\" 0,0,10,10")],
                          finalTree: "screen 393x852\n[0] Text \"Hi\" 0,0,10,10", shots: labels.map { stepShot($0, run: run) })
    }

    @MainActor private func allRefs(_ runner: AgentRunner) -> [[ScreenshotRef]] {
        runner.messages.flatMap(\.content).compactMap { block in
            if case .toolResult(let id, _, _, _, let shots) = block, id.hasPrefix("r") { shots } else { nil }
        }
    }

    @Test func fourPicturesSendThreeImagesAndAlwaysTheFinalScreen() async throws {
        let probe = ShotProbe([stepsReport(["step 1", "step 2", "step 3", "after the steps"])])
        let backend = ScriptedBackend(buildSteps + [tools(call("r1", "run", "{}")), done, done])
        let runner = try makeRunner([], probe: probe, backend: backend)
        await runner.run(prompt: "x")
        let refs = try #require(allRefs(runner).first)
        #expect(refs.map(\.file) == ["ts-agent-T/app-run-1/step-1.jpg", "ts-agent-T/app-run-1/step-2.jpg",
                                     "ts-agent-T/app-run-1/after-the-steps.jpg"])
        #expect(refs.allSatisfy { $0.screen == nil })   // the lists are in the step lines
        let text = try #require(runResults(runner).first?.text)
        #expect(text.contains("Images omitted (at most 3 per run): step 3."))
        #expect(imageBlocks(in: try #require(backend.requests.last).messages) == 3)
    }

    @Test func theThirteenthImageInARequestIsLeftOut() async throws {
        let reports = (1...5).map { stepsReport(["step 1", "step 2", "after the steps"], run: "app-run-\($0)") }
        let probe = ShotProbe(reports)
        let runner = try makeRunner(buildSteps + (1...5).map { tools(call("r\($0)", "run", "{}")) } + [done, done], probe: probe)
        await runner.run(prompt: "x")
        #expect(allRefs(runner).map(\.count) == [3, 3, 3, 3, 0])
        let fifth = try #require(runResults(runner).last?.text)
        #expect(fifth.contains("Images omitted (the limit of 12 per request is reached): step 1, step 2, after the steps."))
    }

    @Test func theRequestCarriesTheSteps() async throws {
        let probe = ShotProbe([])
        let runner = try makeRunner(buildSteps + [tools(call("r1", "run", #"{"steps":[{"op":"back"}]}"#)), done, done], probe: probe)
        await runner.run(prompt: "x")
        #expect(probe.requests.first?.steps == [.back])
    }
}
