import Testing
import Foundation
@testable import EditRunKit

@Suite struct FileHashesTests {
    @Test func hashesAreStableHexSHA256OfTheUTF8Contents() {
        let hashes = FileHashes.compute(["A.swift": "abc"])
        #expect(hashes["A.swift"] == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func changesReportAddedModifiedAndDeletedFiles() {
        let baseline = FileHashes.compute(["Keep.swift": "k", "Edit.swift": "1", "Gone.swift": "g"])
        let current = FileHashes.compute(["Keep.swift": "k", "Edit.swift": "2", "New.swift": "n"])
        let changes = FileHashes.changes(baseline: baseline, current: current)
        #expect(changes == FileHashes.Changes(added: ["New.swift"], modified: ["Edit.swift"], deleted: ["Gone.swift"]))
        #expect(!changes.isEmpty)
    }

    @Test func noBaselineMeansNoChanges() {
        #expect(FileHashes.changes(baseline: nil, current: FileHashes.compute(["A.swift": "x"])).isEmpty)
    }

    @Test func reorderingFilesAloneIsNotAChange() {
        // Hashes are keyed by name, so a different fileOrder yields identical dictionaries.
        let a = FileHashes.compute(["A.swift": "1", "B.swift": "2"])
        let b = FileHashes.compute(["B.swift": "2", "A.swift": "1"])
        #expect(FileHashes.changes(baseline: a, current: b).isEmpty)
    }
}
