import Testing
@testable import EditRunKit

@Suite struct LiveWriteChangeTests {
    private let old = (1...50).map { "line \($0)" }.joined(separator: "\n") + "\n"

    private func rewrite(changing lines: Set<Int>) -> String {
        (1...50).map { lines.contains($0) ? "CHANGED \($0)" : "line \($0)" }.joined(separator: "\n") + "\n"
    }

    @Test func aFinishedFullRewriteThatChangesTwoLinesShowsPlusTwoMinusTwo() {
        let change = LiveWriteChange.compute(old: old, typed: rewrite(changing: [7, 30]), isFinal: true)
        #expect(change == LiveWriteChange(added: 2, removed: 2))
    }

    @Test func aNewFileCountsEveryLineAsAdded() {
        #expect(LiveWriteChange.compute(old: nil, typed: "a\nb\nc\n", isFinal: true) == LiveWriteChange(added: 3, removed: 0))
    }

    @Test func anUnchangedRewriteIsPlusZeroMinusZero() {
        #expect(LiveWriteChange.compute(old: old, typed: old, isFinal: true) == LiveWriteChange(added: 0, removed: 0))
    }

    @Test func midStreamTheCountIsOnlyTheLinesNotInTheOldFileAndRemovedIsUnknown() {
        let typedSoFar = rewrite(changing: [7, 30]).split(separator: "\n").prefix(40).joined(separator: "\n") + "\n"
        let change = LiveWriteChange.compute(old: old, typed: typedSoFar, isFinal: false)
        #expect(change == LiveWriteChange(added: 2, removed: nil))
    }

    @Test func midStreamTheLineBeingTypedIsNotCounted() {
        #expect(LiveWriteChange.compute(old: old, typed: "line 1\nline 2\nNEW LI", isFinal: false).added == 0)
        #expect(LiveWriteChange.compute(old: nil, typed: "a\nb", isFinal: false).added == 1)
    }

    @Test func crlfTextCountsTheSameAsLfMidstream() {
        let lf = LiveWriteChange.compute(old: nil, typed: "a\nb\nc\nd", isFinal: false)
        let crlf = LiveWriteChange.compute(old: nil, typed: "a\r\nb\r\nc\r\nd", isFinal: false)
        #expect(lf.added == 3 && crlf == lf)
        #expect(LiveWriteChange.compute(old: nil, typed: "a\r\nb\r\n", isFinal: false).added == 2)
    }

    @Test func aNewFileStreamingCountsCompletedLines() {
        #expect(LiveWriteChange.compute(old: nil, typed: "a\nb\nc\n", isFinal: false) == LiveWriteChange(added: 3, removed: nil))
    }

    @Test func labelsReadLikeTheFileCard() {
        #expect(LiveWriteChange(added: 1, removed: nil).label == "+1 line")
        #expect(LiveWriteChange(added: 2, removed: 2).label == "+2 −2 lines")
        #expect(LiveWriteChange(added: 0, removed: 0).label == "+0 −0 lines")
    }
}
