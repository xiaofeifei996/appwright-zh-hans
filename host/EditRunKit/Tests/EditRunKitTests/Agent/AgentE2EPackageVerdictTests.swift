import Foundation
import Testing
@testable import EditRunKit

private let wordKit = PackageRecord(url: "https://github.com/appwright-fixtures/wordkit", tag: "1.0.0", products: ["WordKit"])
private let tallyKit = PackageRecord(url: "https://github.com/appwright-fixtures/tallykit", tag: "1.1.0", products: ["TallyKit"])

private func evidence(records: [PackageRecord]?? = nil, compiled: [String]? = nil, marker: Bool = true) -> AgentE2EPackageEvidence {
    AgentE2EPackageEvidence(records: records ?? [wordKit, tallyKit], compiledNames: compiled ?? ["TallyKit", "WordKit", "WordKit"],
                            executableHasPackageCode: marker)
}

private func build(_ skipped: Bool?, packages: [String]?) -> AgentE2EBuild {
    AgentE2EBuild(succeeded: true, errorCount: 0, firstErrorFile: nil, firstErrorLine: nil, hasGuest: true,
                  compileSkipped: skipped, compiledPackages: packages)
}
private func failed() -> AgentE2EBuild {
    AgentE2EBuild(succeeded: false, errorCount: 1, firstErrorFile: "ContentView.swift", firstErrorLine: 7, hasGuest: false)
}

/// The package script's six builds: broken, fixed, with assets (compiled), assets only (skipped), the first with packages
/// (compiled, packages included), then one more after editing the app only.
private func packageBuilds(second: [String]? = [], previous: [String]? = ["TallyKit", "WordKit"]) -> [AgentE2EBuild] {
    [failed(), build(false, packages: nil), build(false, packages: nil), build(true, packages: nil),
     build(false, packages: previous), build(false, packages: second)]
}

private func verdict(_ builds: [AgentE2EBuild]? = nil, _ evidence: AgentE2EPackageEvidence = evidence()) -> (pass: Bool, reasons: [String]) {
    AgentE2EVerdict.evaluate(builds: builds ?? packageBuilds(), outcome: "succeeded", failedBuilds: 1, launchCount: 1,
                             postRequestLaunches: 0, expectedErrorFile: "ContentView.swift", expectedErrorLine: 7,
                             designGuideReads: 1, docsLookups: 1, events: ["read design guide overview", "looked up docs documentation/swiftui/list"],
                             assets: AgentE2EAssetEvidence(packagedFiles: [:], expectedFiles: [:], downloads: [], expectedDownloads: [],
                                                           assetsWritten: [AssetWriteRecord(name: "data.json", bytes: 1), AssetWriteRecord(name: "data.json", bytes: 2)]),
                             packages: evidence)
}

@Suite struct AgentE2EPackageVerdictTests {
    @Test func theExpectedPackageRunHasNoReasons() {
        #expect(evidence().reasons.isEmpty)
        let v = verdict()
        #expect(v.pass, "\(v.reasons)")
    }

    @Test func failsWhenTheRecordHasNoPackages() {
        #expect(evidence(records: .some(nil)).reasons.contains { $0.contains("agent.json") && $0.contains("packages") })
        #expect(evidence(records: [PackageRecord]()).reasons.contains { $0.contains("agent.json") && $0.contains("packages") })
    }

    @Test func failsWhenTheDependencyWasNotPinnedToTheNewestCompatibleTag() {
        let old = PackageRecord(url: tallyKit.url, tag: "1.0.0", products: ["TallyKit"])
        #expect(evidence(records: [wordKit, old]).reasons.contains { $0.contains("tallykit") && $0.contains("1.1.0") })
        let newMajor = PackageRecord(url: tallyKit.url, tag: "2.0.0", products: ["TallyKit"])
        #expect(evidence(records: [wordKit, newMajor]).reasons.contains { $0.contains("tallykit") && $0.contains("1.1.0") })
    }

    @Test func failsWhenARootOrItsDependencyIsMissingFromTheRecord() {
        #expect(evidence(records: [tallyKit]).reasons.contains { $0.contains("wordkit") })
        #expect(evidence(records: [wordKit]).reasons.contains { $0.contains("tallykit") })
    }

    @Test func failsWhenABuildFeedRowIsMissing() {
        #expect(evidence(compiled: ["WordKit"]).reasons.contains { $0.contains("TallyKit") && $0.contains("compiledPackage") })
        #expect(evidence(compiled: []).reasons.contains { $0.contains("compiledPackage") })
    }

    @Test func failsWhenTheLinkedAppHasNoCodeFromThePackage() {
        #expect(evidence(marker: false).reasons.contains { $0.contains("executable") })
    }

    @Test func failsWhenTheRebuildCompiledPackagesAgain() {
        let v = verdict(packageBuilds(second: ["WordKit"]))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("build 6") && $0.contains("packages") })
    }

    @Test func failsWhenTheFirstPackageBuildCompiledNoPackages() {
        let v = verdict(packageBuilds(previous: []))
        #expect(v.reasons.contains { $0.contains("build 5") && $0.contains("packages") })
    }

    @Test func failsWhenTheBuildCountIsWrong() {
        #expect(verdict(Array(packageBuilds().dropLast())).reasons.contains { $0.contains("5 builds ran, expected 6") })
    }

    @Test func aRebuildThatSkippedTheCompileCountsAsNotCompilingPackages() {
        let v = verdict(packageBuilds(second: nil))
        #expect(v.reasons.contains { $0.contains("build 6") })
        let skipped = packageBuilds().dropLast() + [build(true, packages: nil)]
        #expect(verdict(Array(skipped)).pass)
    }
}
