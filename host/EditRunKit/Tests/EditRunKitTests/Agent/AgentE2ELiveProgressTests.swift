import Testing
@testable import EditRunKit

private func written(_ name: String, _ added: Int?, _ removed: Int?, id: Int = 0) -> AgentLogEntry {
    AgentLogEntry(id: id, kind: .fileWritten(name: name, bytes: 1, linesAdded: added, linesRemoved: removed))
}

@Suite struct AgentE2ELiveProgressTests {
    private let scripted = [AgentE2ELiveProgress.ScriptedWrite(name: "A.swift", contents: "a\nb\n"),
                            AgentE2ELiveProgress.ScriptedWrite(name: "A.swift", contents: "a\nB\nc\n")]

    @Test func countsMatchTheDiffOfEachWriteAgainstTheFileItReplaced() {
        // Write 1 replaces the snapshot's "x\n" (+2 −1); write 2 replaces write 1 (+2 −1).
        let result = AgentE2ELiveProgress.evaluate(
            scripted: scripted, snapshot: ["A.swift": "x\n"],
            log: [written("A.swift", 2, 1), written("A.swift", 2, 1, id: 1)], sawLiveCards: ["A.swift"])
        #expect(result.countsMatch)
        #expect(result.reasons.isEmpty)
    }

    @Test func aNewFileCountsEveryLineAsAdded() {
        let result = AgentE2ELiveProgress.evaluate(
            scripted: [scripted[0]], snapshot: [:], log: [written("A.swift", 2, 0)], sawLiveCards: ["A.swift"])
        #expect(result.countsMatch)
    }

    @Test func aWrongCountIsReportedWithBothNumbers() {
        let result = AgentE2ELiveProgress.evaluate(
            scripted: [scripted[0]], snapshot: [:], log: [written("A.swift", 5, 0)], sawLiveCards: ["A.swift"])
        #expect(!result.countsMatch)
        #expect(result.reasons.contains { $0.contains("A.swift") && $0.contains("+5") && $0.contains("+2") })
    }

    @Test func aWriteLoggedWithoutCountsFails() {
        let result = AgentE2ELiveProgress.evaluate(
            scripted: [scripted[0]], snapshot: [:], log: [written("A.swift", nil, nil)], sawLiveCards: ["A.swift"])
        #expect(!result.countsMatch)
    }

    @Test func aMissingOrExtraLoggedWriteFails() {
        let none = AgentE2ELiveProgress.evaluate(scripted: scripted, snapshot: [:], log: [], sawLiveCards: ["A.swift"])
        #expect(!none.countsMatch)
        let extra = AgentE2ELiveProgress.evaluate(scripted: [scripted[0]], snapshot: [:],
                                                  log: [written("A.swift", 2, 0), written("B.swift", 1, 0, id: 1)],
                                                  sawLiveCards: ["A.swift"])
        #expect(!extra.countsMatch)
    }

    @Test func theLiveCardMustHaveBeenSeenForSomeScriptedFile() {
        let never = AgentE2ELiveProgress.evaluate(scripted: [scripted[0]], snapshot: [:],
                                                  log: [written("A.swift", 2, 0)], sawLiveCards: [])
        #expect(never.reasons.contains { $0.contains("live card") })
        let wrongFile = AgentE2ELiveProgress.evaluate(scripted: [scripted[0]], snapshot: [:],
                                                      log: [written("A.swift", 2, 0)], sawLiveCards: ["Other.swift"])
        #expect(wrongFile.reasons.contains { $0.contains("live card") })
    }

    @Test func theVerdictFailsWhenLiveProgressDoes() {
        let bad = AgentE2ELiveProgress.evaluate(scripted: [scripted[0]], snapshot: [:], log: [], sawLiveCards: [])
        let verdict = AgentE2EVerdict.evaluate(
            builds: [], outcome: "succeeded", failedBuilds: 1, launchCount: 1, postRequestLaunches: 0,
            expectedErrorFile: "A.swift", expectedErrorLine: 1, designGuideReads: 1, docsLookups: 1, events: [],
            liveProgress: bad)
        #expect(verdict.reasons.contains { $0.contains("live card") })
    }
}
