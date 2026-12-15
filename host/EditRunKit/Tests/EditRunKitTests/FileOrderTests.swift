import Testing
@testable import EditRunKit

@Suite struct FileOrderTests {
    private let files = ["A.swift", "B.swift", "C.swift", "D.swift"]

    @Test func draggingForwardLandsOnTheTargetsPosition() {
        #expect(FileOrder.moving("A.swift", onto: "C.swift", in: files) == ["B.swift", "C.swift", "A.swift", "D.swift"])
    }

    @Test func draggingBackwardLandsOnTheTargetsPosition() {
        #expect(FileOrder.moving("D.swift", onto: "B.swift", in: files) == ["A.swift", "D.swift", "B.swift", "C.swift"])
    }

    @Test func droppingOnItselfOrAnUnknownFileChangesNothing() {
        #expect(FileOrder.moving("B.swift", onto: "B.swift", in: files) == files)
        #expect(FileOrder.moving("B.swift", onto: "Z.swift", in: files) == files)
        #expect(FileOrder.moving("Z.swift", onto: "B.swift", in: files) == files)
    }

    @Test func resultIsAlwaysAPermutationAcceptedByTheStore() {
        let moved = FileOrder.moving("A.swift", onto: "D.swift", in: files)
        #expect(moved.sorted() == files.sorted())
    }
}
