import Testing
@testable import EditRunKit

@Suite struct UnifiedDiffTests {
    private func lines(_ n: Int, prefix: String = "line") -> String { (1...n).map { "\(prefix)\($0)" }.joined(separator: "\n") + "\n" }

    @Test func aChangedLineShowsAsRemoveAndAddWithContext() {
        let before = lines(10)
        let after = before.replacingOccurrences(of: "line5\n", with: "changed\n")
        let diff = UnifiedDiff.make(name: "A.swift", before: before, after: after)
        #expect(diff == """
        --- a/A.swift
        +++ b/A.swift
        @@ -2,7 +2,7 @@
         line2
         line3
         line4
        -line5
        +changed
         line6
         line7
         line8

        """)
    }

    @Test func identicalTextGivesNoDiff() {
        #expect(UnifiedDiff.make(name: "A.swift", before: "x\n", after: "x\n").isEmpty)
        #expect(UnifiedDiff.make(name: "A.swift", before: nil, after: nil).isEmpty)
    }

    @Test func anAddedFileDiffsAgainstNothing() {
        let diff = UnifiedDiff.make(name: "New.swift", before: nil, after: "a\nb\n")
        #expect(diff == "--- /dev/null\n+++ b/New.swift\n@@ -0,0 +1,2 @@\n+a\n+b\n")
    }

    @Test func aDeletedFileDiffsToNothing() {
        let diff = UnifiedDiff.make(name: "Old.swift", before: "a\nb\n", after: nil)
        #expect(diff == "--- a/Old.swift\n+++ /dev/null\n@@ -1,2 +0,0 @@\n-a\n-b\n")
    }

    @Test func farApartChangesMakeSeparateHunksAndNearOnesMerge() {
        let before = lines(30)
        var farLines = before.split(separator: "\n").map(String.init)
        farLines[2] = "X"; farLines[25] = "Y"
        let far = UnifiedDiff.make(name: "A.swift", before: before, after: farLines.joined(separator: "\n") + "\n")
        #expect(far.components(separatedBy: "@@ -").count - 1 == 2)

        var nearLines = before.split(separator: "\n").map(String.init)
        nearLines[2] = "X"; nearLines[5] = "Y"
        let near = UnifiedDiff.make(name: "A.swift", before: before, after: nearLines.joined(separator: "\n") + "\n")
        #expect(near.components(separatedBy: "@@ -").count - 1 == 1)
    }

    @Test func everyChangedLineAppearsInSomeHunk() {
        let before = lines(40)
        var changed = before.split(separator: "\n").map(String.init)
        for i in [0, 1, 19, 38, 39] { changed[i] = "new\(i)" }
        let diff = UnifiedDiff.make(name: "A.swift", before: before, after: changed.joined(separator: "\n") + "\n")
        for i in [0, 1, 19, 38, 39] { #expect(diff.contains("+new\(i)\n") && diff.contains("-line\(i + 1)\n")) }
    }

    @Test func aLineAddedAtTheEndShowsAsAnAddition() {
        let diff = UnifiedDiff.make(name: "A.swift", before: "a\nb\n", after: "a\nb\nc\n")
        #expect(diff.contains("\n+c\n") && !diff.contains("\n-"))
    }
}
