import Testing
@testable import EditRunKit

private func log(_ kinds: AgentLogEntry.Kind...) -> [AgentLogEntry] {
    kinds.enumerated().map { AgentLogEntry(id: $0.offset, kind: $0.element) }
}

private let fail = AgentLogEntry.Kind.build(succeeded: false, errorCount: 1, errors: [])
private let pass = AgentLogEntry.Kind.build(succeeded: true, errorCount: 0, errors: nil)
private let write = AgentLogEntry.Kind.fileWritten(name: "A.swift", bytes: 1)

@Suite struct AgentBuildFoldTests {
    @Test func aFailureFollowedByASuccessFolds() {
        #expect(AgentBuildFold.resolvedFailures(in: log(fail, write, pass)) == [0])
    }

    @Test func everyFailureBeforeTheSuccessFolds() {
        #expect(AgentBuildFold.resolvedFailures(in: log(fail, write, fail, write, pass)) == [0, 2])
    }

    @Test func aTrailingFailureStaysUnfolded() {
        #expect(AgentBuildFold.resolvedFailures(in: log(fail, pass, write, fail)) == [0])
    }

    @Test func aSuccessBeforeAFailureDoesNotFoldIt() {
        #expect(AgentBuildFold.resolvedFailures(in: log(pass, write, fail)).isEmpty)
    }

    @Test func aLogWithNoBuildsFoldsNothing() {
        #expect(AgentBuildFold.resolvedFailures(in: log(write)).isEmpty)
    }

    @Test func eachRequestsLogFoldsOnItsOwn() {
        let first = log(fail)
        let second = log(pass)
        #expect(AgentBuildFold.resolvedFailures(in: first).isEmpty)
        #expect(AgentBuildFold.resolvedFailures(in: second).isEmpty)
    }
}

@Suite struct AgentLogPresentationLiveProgressTests {
    private let errors = [AgentBuildError(file: "A.swift", line: 3, column: 7, message: "bad")]

    @Test func aWriteWithCountsCarriesItsChangeAndHunk() {
        let entries = log(.toolCall(name: "write_file", target: "A.swift"),
                          .fileWritten(name: "A.swift", bytes: 1_250, linesAdded: 4, linesRemoved: 2))
        let rows = AgentLogPresentation.rows(from: entries, phase: .thinking(turn: 1), hunks: [1: [.added("x")]])
        #expect(rows.count == 1)
        #expect(rows[0].fileChange == AgentFileChange(added: 4, removed: 2, bytes: 1_250, hunk: [.added("x")]))
    }

    @Test func aWriteFromAnOldThreadKeepsThePlainRow() {
        let rows = AgentLogPresentation.rows(from: log(write), phase: .idle)
        #expect(rows[0].fileChange == nil)
        #expect(rows[0].title == "Wrote")
    }

    @Test func aFailedBuildCarriesItsErrorsAndFoldsOnceALaterBuildPasses() {
        let failed = AgentLogEntry.Kind.build(succeeded: false, errorCount: 1, errors: errors)
        let open = AgentLogPresentation.rows(from: log(failed), phase: .idle)
        #expect(open[0].buildFailure == AgentBuildFailure(errorCount: 1, errors: errors, isFixed: false))
        let folded = AgentLogPresentation.rows(from: log(failed, write, pass), phase: .idle)
        #expect(folded[0].buildFailure?.isFixed == true)
    }

    @Test func aFailedBuildFromAnOldThreadKeepsThePlainRow() {
        let rows = AgentLogPresentation.rows(from: log(.build(succeeded: false, errorCount: 2)), phase: .idle)
        #expect(rows[0].buildFailure == nil)
        #expect(rows[0].title == "Build failed")
    }
}
