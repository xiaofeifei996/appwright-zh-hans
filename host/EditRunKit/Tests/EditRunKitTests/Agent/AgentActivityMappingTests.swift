import Testing
import Foundation
import AgentActivityModel
@testable import EditRunKit

@Suite struct AgentActivityMappingTests {
    private func map(_ phase: AgentRunner.Phase, turns: Int = 3, lastBuild: BuildBadge? = nil,
                     pause: AgentActivityPause? = nil, log: [AgentLogEntry] = []) -> AgentActivityState {
        AgentActivityMapping.state(runnerPhase: phase, turns: turns, caps: .init(maxTurns: 40),
                                   lastBuild: lastBuild, pause: pause, log: log)
    }
    private func entry(_ id: Int, _ kind: AgentLogEntry.Kind) -> AgentLogEntry { .init(id: id, kind: kind) }
    private let batch = AgentQuestionBatch(toolUseID: "t", questions: [])

    @Test func everyAppTintHasAHexTheActivityCanRender() {
        for tint in AppTint.allCases {
            let hex = AgentActivityMapping.tintHex(tint)
            #expect(hex.range(of: "^#[0-9A-F]{6}$", options: .regularExpression) != nil, "\(tint.rawValue) -> \(hex)")
        }
        #expect(Set(AppTint.allCases.map(AgentActivityMapping.tintHex)).count == AppTint.allCases.count)
    }

    @Test func idleAndThinkingMapToThinking() {
        #expect(map(.idle).phase == .thinking)
        #expect(map(.thinking(turn: 2)).phase == .thinking)
    }
    @Test func runningTheAppReadsAsThinkingWithATestingLineNotReadyToTest() {
        let state = map(.runningApp)
        #expect(state.phase == .thinking && state.line == "Testing the app…")
        // The user has nothing to do while the check runs; only a pause for the foreground asks for them.
        #expect(map(.paused(.run)).phase == .readyToTest)
    }
    @Test func writeAndDeleteToolsMapToEditing() {
        #expect(map(.tool(name: "write_file")).phase == .editing)
        #expect(map(.tool(name: "delete_file")).phase == .editing)
        #expect(map(.tool(name: "edit_file")).phase == .editing)
    }
    @Test func otherToolsStayThinking() {
        #expect(map(.tool(name: "read_file")).phase == .thinking)
    }
    @Test func buildingAndAskingMap() {
        #expect(map(.building).phase == .building)
        #expect(map(.asking(batch)).phase == .asking)
    }
    @Test func aRunPauseMapsToReadyToTest() {
        #expect(map(.thinking(turn: 1), pause: .run).phase == .readyToTest)
        #expect(map(.thinking(turn: 1), pause: .finalCheck).phase == .readyToTest)
    }
    @Test func anAnswerHasItsOwnLineNotBuiltSuccessfully() {
        let answered = map(.finished(.answered))
        #expect(answered.phase == .done)
        #expect(answered.line == "Answered")
        #expect(map(.finished(.succeeded(launched: true))).line == "Built successfully")
    }
    @Test func finishedOutcomesMap() {
        #expect(map(.finished(.succeeded(launched: true))).phase == .done)
        #expect(map(.finished(.turnLimit)).phase == .failed)
        #expect(map(.finished(.apiError("x"))).phase == .failed)
        #expect(map(.finished(.cancelled)).phase == .stopped)
    }
    @Test func carriesTurnsCapAndLastBuild() {
        let s = map(.thinking(turn: 7), turns: 7, lastBuild: BuildBadge(succeeded: false, seconds: 12))
        #expect(s.turnsUsed == 7); #expect(s.turnCap == 40)
        #expect(s.lastBuild == BuildBadge(succeeded: false, seconds: 12))
    }
    @Test func buildLineReportsErrorsFixedAfterAFailedBuild() {
        let log = [entry(1, .build(succeeded: false, errorCount: 2))]
        #expect(map(.building, log: log).line == "Rebuilding after fixing 2 errors")
        #expect(map(.building, log: [entry(1, .build(succeeded: false, errorCount: 1))]).line == "Rebuilding after fixing 1 error")
        #expect(map(.building).line == "Building…")
    }
    @Test func theBuildBadgeIsHiddenWhileABuildIsRunningAndShownAgainAfter() {
        let badge = BuildBadge(succeeded: false, seconds: 12)
        #expect(map(.building, lastBuild: badge).lastBuild == nil)
        #expect(map(.thinking(turn: 2), lastBuild: badge).lastBuild == badge)
        #expect(map(.thinking(turn: 2), lastBuild: badge, pause: .run).lastBuild == badge)
    }
    @Test func editingLineNamesTheLastFile() {
        let log = [entry(1, .fileWritten(name: "App.swift", bytes: 10))]
        #expect(map(.tool(name: "write_file"), log: log).line == "Editing App.swift")
    }
    @Test func askingLineCountsQuestions() {
        let log = [entry(1, .askedQuestions(count: 2))]
        #expect(map(.asking(batch), log: log).line == "2 questions for you")
    }
    @Test func aFinishedRequestWinsOverAPause() {
        #expect(map(.finished(.cancelled), pause: .run).phase == .stopped)
        #expect(map(.finished(.succeeded(launched: true)), pause: .finalCheck).phase == .done)
        #expect(map(.finished(.turnLimit), pause: .run).phase == .failed)
    }
    @Test func lineIsCappedByUTF8BytesOnACharacterBoundary() {
        let log = [entry(1, .fileWritten(name: String(repeating: "😀", count: 100), bytes: 1))]
        let line = map(.tool(name: "write_file"), log: log).line
        #expect(line.utf8.count <= AgentActivityMapping.maxLineBytes)
        #expect(line.hasSuffix("…"))
        #expect(line.dropLast().allSatisfy { $0 == "😀" || "Editing ".contains($0) })
    }
    @Test func lineIsTruncatedToSixtyCharacters() {
        let log = [entry(1, .fileWritten(name: String(repeating: "x", count: 200), bytes: 1))]
        let line = map(.tool(name: "write_file"), log: log).line
        #expect(line.utf8.count == AgentActivityMapping.maxLineBytes)
        #expect(line.hasSuffix("…"))
    }
    @Test func stateAndAttributesEncodeUnderFourKBWorstCase() throws {
        let log = [entry(1, .fileWritten(name: String(repeating: "😀", count: 100), bytes: 1))]
        let state = map(.tool(name: "write_file"), turns: 999_999, lastBuild: BuildBadge(succeeded: false, seconds: Int.max), log: log)
        let attrs = AgentActivityAttributes(projectID: UUID().uuidString, projectName: String(repeating: "😀", count: 100),
                                            symbol: String(repeating: "s", count: 60), tintHex: "#FFFFFF")
        let size = try JSONEncoder().encode(state).count + JSONEncoder().encode(attrs).count
        #expect(size < 4096)
    }
}
