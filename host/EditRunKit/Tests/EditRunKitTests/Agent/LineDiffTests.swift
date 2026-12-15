import Testing
import Foundation
@testable import EditRunKit

@Suite struct LineDiffTests {
    @Test func aNewFileIsAllAdded() {
        let change = LineDiff.compute(old: nil, new: "a\nb\nc\n")
        #expect(change.added == 3)
        #expect(change.removed == 0)
        #expect(change.hunk == [.added("a"), .added("b"), .added("c")])
    }

    @Test func anEditCountsOnlyChangedLinesAndKeepsContext() {
        let change = LineDiff.compute(old: "a\nb\nc\nd\n", new: "a\nB\nc\nd\n")
        #expect(change.added == 1)
        #expect(change.removed == 1)
        #expect(change.hunk == [.context("a"), .removed("b"), .added("B"), .context("c"), .context("d")])
    }

    @Test func insertionsAndDeletionsInTheMiddleAreCounted() {
        let change = LineDiff.compute(old: "1\n2\n3\n4\n5\n", new: "1\n3\nX\nY\n5\n")
        #expect(change.added == 2)
        #expect(change.removed == 2)
    }

    @Test func anIdenticalRewriteHasNoHunkSoTheCardDoesNotExpand() {
        let same = LineDiff.compute(old: "a\nb\nc\n", new: "a\nb\nc\n")
        #expect(same.added == 0 && same.removed == 0)
        #expect(same.hunk.isEmpty)
        #expect(LineDiff.compute(old: "a\r\nb\r\n", new: "a\nb\n").hunk.isEmpty)
    }

    @Test func emptyToEmptyIsNoChange() {
        let change = LineDiff.compute(old: "", new: "")
        #expect(change.added == 0 && change.removed == 0)
        #expect(change.hunk.isEmpty)
    }

    @Test func emptyOldFileIsAllAdded() {
        let change = LineDiff.compute(old: "", new: "x\ny")
        #expect(change.added == 2 && change.removed == 0)
    }

    @Test func crlfAgainstLFIsNoChange() {
        let change = LineDiff.compute(old: "a\r\nb\r\n", new: "a\nb\n")
        #expect(change.added == 0 && change.removed == 0)
    }

    @Test func aTrailingNewlineIsNotALine() {
        #expect(LineDiff.compute(old: "a\nb", new: "a\nb\n").added == 0)
        #expect(LineDiff.compute(old: nil, new: "a\nb\n").added == 2)
    }

    @Test func deletingEverythingIsAllRemoved() {
        let change = LineDiff.compute(old: "a\nb\n", new: "")
        #expect(change.added == 0 && change.removed == 2)
    }

    @Test func theHunkIsCappedAtTwelveLines() {
        let new = (1...100).map { "line \($0)" }.joined(separator: "\n")
        let change = LineDiff.compute(old: nil, new: new)
        #expect(change.added == 100)
        #expect(change.hunk.count == LineDiff.hunkCap)
        #expect(change.hunk.first == .added("line 1"))
    }

    @Test func aLargeFileIsCountedQuicklyByTheFallback() {
        let old = (0..<20_000).map { "old \($0)" }.joined(separator: "\n")
        let new = (0..<20_000).map { $0 % 2 == 0 ? "old \($0)" : "new \($0)" }.joined(separator: "\n")
        let started = Date()
        let change = LineDiff.compute(old: old, new: new)
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(change.added == 10_000)
        #expect(change.removed == 10_000)
        #expect(change.hunk.isEmpty)
    }
}
