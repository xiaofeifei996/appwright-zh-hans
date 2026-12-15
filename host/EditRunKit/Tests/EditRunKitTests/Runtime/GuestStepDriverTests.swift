import Foundation
import Testing
@testable import EditRunKit

/// The host half of P-11's steps, against a fake guest that answers in a temporary capture folder on a fake clock.
@MainActor
@Suite struct GuestStepDriverTests {
    private let container = FileManager.default.temporaryDirectory.appendingPathComponent("steps-\(UUID().uuidString)")
    private let runId = UUID().uuidString
    private var directory: URL { GuestCaptureLocation.directory(container: container, runId: runId) }
    private let token = "6F9619FF-8B86-D011-B42D-00C04FC964FF"

    init() throws { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }

    /// Answers step `i` with `answers[i]` once `answerAfterMs` of fake time has passed since it became current; a nil
    /// answer never comes. `dieAtStep`/`hideAtStep` end the app when that step becomes current.
    final class Guest {
        var nowMs = 0
        var answers: [String?] = []
        var shotPNG: Data? = Data("PNG fake".utf8)
        var answerAfterMs = 100
        var dieAtStep: Int?
        var hideAtStep: Int?
        var alive = true
        var hidden = false
        var triggered: [String] = []
        var actSeen: String?
        var current = 0
        var currentSince = 0
    }

    private struct FakeProcessor: ScreenshotProcessing {
        func process(png: Data) throws -> ProcessedShot {
            guard png.starts(with: Data("PNG".utf8)) else { throw ImageReencodingError.undecodable }
            return ProcessedShot(jpeg: EncodedImage(data: Data("JPG".utf8), width: 10, height: 20), blank: false)
        }
    }

    private func answerJSON(_ status: String, _ tree: String = "screen 1x1\n[0] Button \"Add\" 0,0,1,1") -> String {
        let escaped = tree.replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n")
        return #"{"status":"\#(status)","tree":"\#(escaped)"}"#
    }

    private func driver(_ guest: Guest, steps: [AgentRunStep]) -> GuestStepDriver {
        let directory = directory, token = token
        return GuestStepDriver(
            captureDirectory: directory, processor: FakeProcessor(), makeToken: { token },
            trigger: { token in
                guest.triggered.append(token)
                guest.actSeen = try? String(contentsOf: directory.appendingPathComponent("req-\(token).act"), encoding: .utf8)
                guest.currentSince = guest.nowMs
            },
            isAlive: { guest.alive }, isHidden: { guest.hidden },
            tick: {
                guest.nowMs += GuestStepDriver.pollMs
                let i = guest.current
                if guest.dieAtStep == i { guest.alive = false; return }
                if guest.hideAtStep == i { guest.hidden = true; return }
                guard i < guest.answers.count, let answer = guest.answers[i], guest.nowMs - guest.currentSince >= guest.answerAfterMs else { return }
                let base = directory.appendingPathComponent("req-\(token)-\(i)")
                try? Data(answer.utf8).write(to: base.appendingPathExtension("json"))
                if steps.indices.contains(i), steps[i].isShot, let png = guest.shotPNG { try? png.write(to: base.appendingPathExtension("png")) }
                guest.current += 1
                guest.currentSince = guest.nowMs
            },
            now: { guest.nowMs })
    }

    private func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    @Test func eachStepGetsTheGuestsStatusAndTree() async throws {
        let guest = Guest()
        let steps: [AgentRunStep] = [.tap(id: 0, label: "Add"), .back, .tap(id: 4, label: "Gone")]
        guest.answers = [answerJSON("ok"), answerJSON("noEffect"), answerJSON("stale")]
        let run = await driver(guest, steps: steps).run(steps)
        #expect(run.results.map(\.status) == [.ok, .noEffect, .stale])
        #expect(run.results.map(\.step) == steps)
        #expect(run.results.first?.tree == "screen 1x1\n[0] Button \"Add\" 0,0,1,1")
        #expect(run.ended == nil)
        #expect(guest.triggered == [token])
        #expect(guest.actSeen == AgentRunSteps.actJSON(steps))   // the request exists when the trigger fires
        #expect(files().isEmpty)   // everything is cleaned up
    }

    @Test func eachStepIsReportedAsItStartsAndNoneAfterTheSequenceEnds() async throws {
        let guest = Guest()
        let steps: [AgentRunStep] = [.back, .back, .back, .back]
        guest.answers = [answerJSON("ok"), answerJSON("ok"), nil]
        var started: [Int] = []
        _ = await driver(guest, steps: steps).run(steps) { started.append($0) }
        #expect(started == [0, 1, 2])   // step 3 timed out, so step 4 never started
    }

    @Test func aStepWithNoAnswerTimesOutAtExactly2500MsAndEndsTheSequence() async throws {
        let guest = Guest()
        let steps: [AgentRunStep] = [.tap(id: 0, label: "Add"), .tap(id: 1, label: "B"), .shot]
        guest.answers = [answerJSON("ok"), nil]
        let run = await driver(guest, steps: steps).run(steps)
        #expect(run.results.map(\.status) == [.ok, .timeout, .notRun])
        #expect(guest.nowMs - guest.currentSince == GuestStepDriver.stepTimeoutMs)
    }

    @Test func aWaitStepGetsItsOwnTimeOnTopOfTheStepTimeout() async throws {
        let guest = Guest()
        let steps: [AgentRunStep] = [.wait(ms: 2000)]
        guest.answers = [answerJSON("ok")]
        guest.answerAfterMs = 4000
        let run = await driver(guest, steps: steps).run(steps)
        #expect(run.results.map(\.status) == [.ok])
    }

    @Test func theTotalBudgetCutsOffASlowSequence() async throws {
        let guest = Guest()
        let steps = Array(repeating: AgentRunStep.wait(ms: 2000), count: 8) + [.shot]
        guest.answers = Array(repeating: answerJSON("ok"), count: 9)
        guest.answerAfterMs = 4000   // 9 × 4 s is past the 25 s budget
        let run = await driver(guest, steps: steps).run(steps)
        #expect(run.results.prefix(6).allSatisfy { $0.status == .ok })
        #expect(run.results[6].status == .timeout)
        #expect(run.results.dropFirst(7).allSatisfy { $0.status == .notRun })
        #expect(guest.nowMs <= GuestStepDriver.totalBudgetMs)
    }

    @Test func aPlantedAnswerRefusesTheWholeRequest() async throws {
        let guest = Guest()
        try Data(answerJSON("ok").utf8).write(to: directory.appendingPathComponent("req-\(token)-1.json"))
        let steps: [AgentRunStep] = [.back, .back]
        let run = await driver(guest, steps: steps).run(steps)
        #expect(run.results.map(\.status) == [.notRun, .notRun])
        #expect(guest.triggered.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("req-\(token).act").path))
    }

    @Test func anUnknownStatusIsNoAnswer() async throws {
        let guest = Guest()
        guest.answers = [answerJSON("tapped-it-honest"), #"{"tree":"x"}"#, "not json"]
        let steps: [AgentRunStep] = [.back, .back, .back]
        let run = await driver(guest, steps: steps).run(steps)
        #expect(run.results.map(\.status) == [.noAnswer, .noAnswer, .noAnswer])
    }

    /// The guest caps the tree at 4 KB of UTF-8, but its JSON may escape every character (`\\uXXXX` is 6 bytes for
    /// a 3-byte CJK character): a full tree of Japanese labels must still be read.
    @Test func aLongCJKTreeInEscapedJSONIsRead() async throws {
        let label = String(repeating: "買い物リスト", count: 333)   // ≈ 6 KB of UTF-8
        let tree = "screen 1x1\n[0] Button \"\(label)\" 0,0,1,1"
        let escaped = tree.unicodeScalars.map { $0.isASCII ? ($0 == "\n" ? "\\n" : $0 == "\"" ? "\\\"" : String($0)) : String(format: "\\u%04x", $0.value) }.joined()
        let answer = #"{"status":"ok","tree":"\#(escaped)"}"#
        #expect(answer.utf8.count > 8 * 1024)
        let guest = Guest()
        guest.answers = [answer]
        let run = await driver(guest, steps: [.back]).run([.back])
        #expect(run.results.map(\.status) == [.ok])
        #expect(run.results.first?.tree == tree)
    }

    @Test func anOversizedAnswerIsIgnored() async throws {
        let guest = Guest()
        guest.answers = [answerJSON("ok", "screen 1x1\n" + String(repeating: "x", count: 40_000))]
        let run = await driver(guest, steps: [.back]).run([.back])
        #expect(run.results.map(\.status) == [.noAnswer])
        #expect(run.results.first?.tree == nil)
    }

    @Test func aDeathMidSequenceLeavesTheRestNotRun() async throws {
        let guest = Guest()
        guest.answers = [answerJSON("ok"), answerJSON("ok"), answerJSON("ok")]
        guest.dieAtStep = 1
        let steps: [AgentRunStep] = [.back, .back, .back]
        let run = await driver(guest, steps: steps).run(steps)
        #expect(run.results.map(\.status) == [.ok, .notRun, .notRun])
        #expect(run.ended == .exited)
        #expect(files().isEmpty)
    }

    @Test func hidingTheAppEndsTheSequence() async throws {
        let guest = Guest()
        guest.answers = [answerJSON("ok"), answerJSON("ok")]
        guest.hideAtStep = 0
        let run = await driver(guest, steps: [.back, .back]).run([.back, .back])
        #expect(run.results.map(\.status) == [.notRun, .notRun])
        #expect(run.ended == .hidden)
    }

    @Test func aShotStepWaitsForItsPNG() async throws {
        let guest = Guest()
        let steps: [AgentRunStep] = [.shot]
        guest.answers = [answerJSON("ok")]
        let run = await driver(guest, steps: steps).run(steps)
        let shot = try #require(run.results.first?.shot)
        #expect(shot.png == Data("PNG fake".utf8))
        #expect(shot.processed.jpeg?.width == 10)
    }

    @Test func aShotWhosePNGNeverComesTimesOut() async throws {
        let guest = Guest()
        guest.shotPNG = nil
        guest.answers = [answerJSON("ok")]
        let run = await driver(guest, steps: [.shot]).run([.shot])
        #expect(run.results.map(\.status) == [.timeout])
    }

    /// The guest couldn't draw (nothing on screen, or too big): it says so, and the step finishes without a picture
    /// instead of waiting out its time for a PNG that will never come.
    @Test func aShotTheGuestCouldNotDrawIsOkWithoutAPictureAndWithoutWaiting() async throws {
        let guest = Guest()
        guest.shotPNG = nil
        guest.answers = [#"{"status":"ok","noShot":true,"tree":"screen 1x1\n"}"#, answerJSON("ok")]
        let run = await driver(guest, steps: [.shot, .back]).run([.shot, .back])
        #expect(run.results.map(\.status) == [.ok, .ok])
        #expect(run.results.first?.shot == nil)
        #expect(run.results.first?.tree == "screen 1x1\n")
        #expect(guest.nowMs < GuestStepDriver.stepTimeoutMs)
    }

    /// A cancelled task's sleeps return at once: the driver must stop instead of spinning until its budget runs out.
    @Test func aCancelledRunStopsAtOnceAndLeavesTheStepsNotRun() async throws {
        let guest = Guest()
        guest.answers = [nil, nil]
        let steps: [AgentRunStep] = [.back, .back]
        let driver = driver(guest, steps: steps)
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await driver.run(steps)
        }
        let run = await task.value
        #expect(run.results.map(\.status) == [.notRun, .notRun])
        #expect(run.ended == .hidden)
        #expect(guest.nowMs == 0)   // not a single poll
        #expect(files().isEmpty)
    }

    @Test func aDeadAppRunsNothing() async throws {
        let guest = Guest()
        guest.alive = false
        let run = await driver(guest, steps: [.back]).run([.back])
        #expect(run.results.map(\.status) == [.notRun])
        #expect(run.ended == .exited)
        #expect(guest.triggered.isEmpty)
    }
}
