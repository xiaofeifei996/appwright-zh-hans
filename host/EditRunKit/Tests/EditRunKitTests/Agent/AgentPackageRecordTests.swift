import Foundation
import Testing
@testable import EditRunKit

private func entries(_ kinds: AgentLogEntry.Kind...) -> [AgentLogEntry] {
    kinds.enumerated().map { AgentLogEntry(id: $0.offset, kind: $0.element) }
}

@Suite struct AgentPackageRecordTests {
    private func record(packages: [PackageRecord]? = nil) -> AgentRunRecord {
        AgentRunRecord(prompt: "p", model: "m", servedModels: [], turns: 1, builds: 1, failedBuilds: 0, outcome: "succeeded",
                       outcomeDetail: nil, usage: TokenUsage(), estimatedCostUSD: nil, wallTimeSeconds: 0, files: [], packages: packages)
    }

    @Test func packagesRoundTripAndOlderRecordsDecodeWithoutThem() throws {
        let kit = PackageRecord(url: "https://github.com/o/tallykit", tag: "1.1.0", products: ["TallyKit"])
        let decoded = try AgentRunRecord.decode(record(packages: [kit]).encoded())
        #expect(decoded.packages == [kit])
        let legacy = String(decoding: try record().encoded(), as: UTF8.self)
        #expect(!legacy.contains("packages"), "no key when there are none")
        #expect(try AgentRunRecord.decode(Data(legacy.utf8)).packages == nil)
        #expect(AgentRunRecord.currentSchema == 1, "optional field: no schema bump")
    }

    @Test func aPackageRecordKeepsTheUrlTagAndProductsOfAnInstalledPackage() {
        let installed = InstalledPackage(name: "TallyKit", url: "https://github.com/o/tallykit", tag: "1.1.0", license: "MIT",
                                         products: ["TallyKit"], usedProducts: [], modules: ["TallyCore"], isRoot: false, requirement: nil)
        #expect(PackageRecord(installed) == PackageRecord(url: "https://github.com/o/tallykit", tag: "1.1.0", products: ["TallyKit"]))
    }

    @Test func theFeedShowsAddedAndCompiledPackages() {
        let rows = AgentLogPresentation.rows(
            from: entries(.toolCall(name: "add_package", target: "https://github.com/o/wordkit"),
                          .addedPackage(name: "WordKit", tag: "1.0.0", license: "MIT"),
                          .compiledPackage(name: "WordKit", index: 3, total: 5, milliseconds: 1_240)), phase: .idle)
        #expect(rows.map(\.title) == ["Added WordKit 1.0.0", "Compiled WordKit (3 of 5)"])
        #expect(rows[0].detail == "MIT")
        #expect(rows[0].tone == .accent)
        #expect(rows[1].detail == "1.2 s")
    }

    @Test func aPackageWithoutALicenseHasNoDetail() {
        let rows = AgentLogPresentation.rows(from: entries(.toolCall(name: "add_package", target: "u"),
                                                           .addedPackage(name: "K", tag: "2.0.0", license: nil)), phase: .idle)
        #expect(rows.map(\.title) == ["Added K 2.0.0"] && rows[0].detail == nil)
    }

    @Test func aRemovedPackageIsAQuietRowAndAFailedAddNamesTheTool() {
        let removed = AgentLogPresentation.rows(from: entries(.toolCall(name: "remove_package", target: "WordKit"),
                                                              .removedPackage(name: "WordKit")), phase: .idle)
        #expect(removed.map(\.title) == ["Removed WordKit"] && removed[0].tone == .muted)
        let failed = AgentLogPresentation.rows(from: entries(.toolCall(name: "add_package", target: "u"),
                                                             .toolError(name: "add_package", message: "no")), phase: .idle)
        #expect(failed.map(\.title) == ["Add package failed"])
    }

    @Test func theProgressLineDescribesPackageEvents() {
        #expect(AgentProgressLine.event(.addedPackage(name: "WordKit", tag: "1.0.0", license: "MIT")) == "added package WordKit 1.0.0 (MIT)")
        #expect(AgentProgressLine.event(.addedPackage(name: "K", tag: "1.0.0", license: nil)) == "added package K 1.0.0")
        #expect(AgentProgressLine.event(.compiledPackage(name: "WordKit", index: 2, total: 5, milliseconds: 80)) == "compiled WordKit (2 of 5) in 80 ms")
        #expect(AgentProgressLine.event(.removedPackage(name: "WordKit")) == "removed package WordKit")
    }
}
