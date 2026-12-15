import Foundation
import Testing
@testable import EditRunKit

private func broken(file: String? = "ContentView.swift", line: Int? = 7, errors: Int = 1, guest: Bool = false,
                    succeeded: Bool = false) -> AgentE2EBuild {
    AgentE2EBuild(succeeded: succeeded, errorCount: errors, firstErrorFile: file, firstErrorLine: line, hasGuest: guest)
}
private func fixed(succeeded: Bool = true, guest: Bool = true) -> AgentE2EBuild {
    AgentE2EBuild(succeeded: succeeded, errorCount: 0, firstErrorFile: nil, firstErrorLine: nil, hasGuest: guest)
}

private let guidanceEvents = ["call design_guide overview", "read design guide overview",
                              "call apple_docs documentation/swiftui/list", "looked up docs documentation/swiftui/list (SwiftUI › List)"]

private func verdict(_ builds: [AgentE2EBuild]? = nil, outcome: String = "succeeded", failedBuilds: Int = 1,
                     launches: Int = 1, after: Int = 0, guideReads: Int? = 1, docsLookups: Int? = 1,
                     events: [String] = guidanceEvents) -> (pass: Bool, reasons: [String]) {
    AgentE2EVerdict.evaluate(builds: builds ?? [broken(), fixed()], outcome: outcome, failedBuilds: failedBuilds,
                             launchCount: launches, postRequestLaunches: after, expectedErrorFile: "ContentView.swift", expectedErrorLine: 7,
                             designGuideReads: guideReads, docsLookups: docsLookups, events: events)
}

// MARK: Assets

private let deck4 = Data(#"[1,2,3,4]"#.utf8)
private let png = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])

private func skipped(_ skipped: Bool?) -> AgentE2EBuild {
    AgentE2EBuild(succeeded: true, errorCount: 0, firstErrorFile: nil, firstErrorLine: nil, hasGuest: true, compileSkipped: skipped)
}
/// The asset script's four builds: broken, fixed, with assets (compiled), then assets only (skipped).
private func assetBuilds(_ last: Bool? = true, previous: Bool? = false) -> [AgentE2EBuild] {
    [broken(), skipped(false), skipped(previous), skipped(last)]
}
private func evidence(packaged: [String: Data]? = nil, downloads: [AssetDownloadRecord]? = nil,
                      writes: [AssetWriteRecord]? = nil) -> AgentE2EAssetEvidence {
    AgentE2EAssetEvidence(
        packagedFiles: packaged ?? ["data.json": deck4, "tiny.png": png], expectedFiles: ["data.json": deck4, "tiny.png": png],
        downloads: downloads ?? [AssetDownloadRecord(host: "fixture.invalid", bytes: 7, name: "tiny.png")],
        expectedDownloads: [AssetDownloadRecord(host: "fixture.invalid", bytes: 7, name: "tiny.png")],
        assetsWritten: writes ?? [AssetWriteRecord(name: "data.json", bytes: 5), AssetWriteRecord(name: "data.json", bytes: 9)])
}
private func assetVerdict(_ builds: [AgentE2EBuild]? = nil, _ evidence: AgentE2EAssetEvidence = evidence()) -> (pass: Bool, reasons: [String]) {
    AgentE2EVerdict.evaluate(builds: builds ?? assetBuilds(), outcome: "succeeded", failedBuilds: 1, launchCount: 1,
                             postRequestLaunches: 0, expectedErrorFile: "ContentView.swift", expectedErrorLine: 7,
                             designGuideReads: 1, docsLookups: 1, events: guidanceEvents, assets: evidence)
}

@Suite struct AgentE2EAssetVerdictTests {
    @Test func theExpectedAssetRunPasses() {
        let v = assetVerdict()
        #expect(v.pass, "\(v.reasons)")
    }

    @Test func failsWhenAnAssetIsMissingFromThePackagedApp() {
        let v = assetVerdict(nil, evidence(packaged: ["data.json": deck4]))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("tiny.png") && $0.contains(".app") })
    }

    @Test func failsWhenThePackagedAssetHasTheWrongBytes() {
        let v = assetVerdict(nil, evidence(packaged: ["data.json": Data("[1,2,3]".utf8), "tiny.png": png]))
        #expect(v.reasons.contains { $0.contains("data.json") && $0.contains("bytes") })
    }

    @Test func failsWhenTheAssetOnlyBuildCompiled() {
        let v = assetVerdict(assetBuilds(false))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("compileSkipped") && $0.contains("build 4") })
    }

    @Test func failsWhenTheBuildThatChangedSourcesWasSkipped() {
        let v = assetVerdict(assetBuilds(true, previous: true))
        #expect(v.reasons.contains { $0.contains("build 3") })
    }

    @Test func failsWhenCompileSkippedIsUnreadable() {
        #expect(!assetVerdict(assetBuilds(nil)).pass)
    }

    @Test func failsOnWrongDownloadOrWriteRecords() {
        #expect(assetVerdict(nil, evidence(downloads: [])).reasons.contains { $0.contains("downloads") })
        #expect(assetVerdict(nil, evidence(writes: [AssetWriteRecord(name: "data.json", bytes: 5)])).reasons.contains { $0.contains("assetsWritten") })
    }

    @Test func withAssetsFourBuildsAreExpected() {
        let v = assetVerdict(Array(assetBuilds().prefix(3)))
        #expect(v.reasons.contains { $0.contains("4") && $0.contains("builds") })
    }
}

@Suite struct AgentE2EVerdictTests {
    @Test func theExpectedRunPasses() {
        let v = verdict()
        #expect(v.pass)
        #expect(v.reasons.isEmpty)
    }

    @Test(arguments: [(0, 1), (2, 1), (1, 0), (1, 2)] as [(Int, Int)])
    func failsUnlessTheRecordCountsOneGuideReadAndOneDocsLookup(reads: Int, lookups: Int) {
        let v = verdict(guideReads: reads, docsLookups: lookups)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("agent.json") })
    }

    @Test(arguments: [(0, 1), (2, 1), (1, 0), (1, 2)] as [(Int, Int)])
    func failsUnlessTheRecordCountsOnePageReadAndOneWebSearch(reads: Int, searches: Int) {
        let v = AgentE2EVerdict.evaluate(builds: [broken(), fixed()], outcome: "succeeded", failedBuilds: 1, launchCount: 1,
                                         postRequestLaunches: 0, expectedErrorFile: "ContentView.swift", expectedErrorLine: 7,
                                         designGuideReads: 1, docsLookups: 1, webReads: reads, webSearches: searches,
                                         events: guidanceEvents)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("page reads") })
    }

    @Test func failsForARecordWithNoWebCounts() {
        let v = AgentE2EVerdict.evaluate(builds: [broken(), fixed()], outcome: "succeeded", failedBuilds: 1, launchCount: 1,
                                         postRequestLaunches: 0, expectedErrorFile: "ContentView.swift", expectedErrorLine: 7,
                                         designGuideReads: 1, docsLookups: 1, webReads: nil, webSearches: nil,
                                         events: guidanceEvents)
        #expect(!v.pass)
    }

    @Test func failsForARecordWrittenBeforeGuidanceExisted() {
        #expect(!verdict(guideReads: nil, docsLookups: nil).pass)
    }

    @Test func failsIfTheLogHasNoGuideRowOrNoDocsRow() {
        let noGuide = verdict(events: guidanceEvents.filter { !$0.hasPrefix("read design guide") })
        #expect(noGuide.reasons.contains { $0.contains("design guide") })
        let noDocs = verdict(events: guidanceEvents.filter { !$0.hasPrefix("looked up docs") })
        #expect(noDocs.reasons.contains { $0.contains("docs") })
    }

    @Test func failsIfTheBrokenBuildSucceeded() {
        let v = verdict([broken(succeeded: true), fixed()])
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("build 1") && $0.contains("succeeded") })
    }

    @Test(arguments: [("Other.swift", 7), ("ContentView.swift", 8), (nil, nil)] as [(String?, Int?)])
    func failsIfTheErrorIsNotMappedToTheBrokenLine(file: String?, line: Int?) {
        let v = verdict([broken(file: file, line: line), fixed()])
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("mapped") })
    }

    @Test func failsIfTheBrokenBuildReportsMoreThanOneError() {
        #expect(!verdict([broken(errors: 2), fixed()]).pass)
    }

    @Test func failsIfTheBrokenBuildPackagedAGuest() {
        #expect(!verdict([broken(guest: true), fixed()]).pass)
    }

    @Test func failsIfTheFixedBuildFailed() {
        let v = verdict([broken(), fixed(succeeded: false)])
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("build 2") })
    }

    @Test func failsIfTheFixedBuildPackagedNoGuest() {
        #expect(!verdict([broken(), fixed(guest: false)]).pass)
    }

    @Test(arguments: [0, 1, 3])
    func failsUnlessExactlyTwoBuildsRan(count: Int) {
        let builds = [broken(), fixed(), fixed()].prefix(count)
        let v = verdict(Array(builds))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("builds") })
    }

    @Test func failsIfTheRunDidNotSucceed() {
        let v = verdict(outcome: "failed_builds")
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("failed_builds") })
    }

    @Test(arguments: [0, 2, 3])
    func failsIfTheFailedBuildCountIsNotOne(count: Int) {
        let v = verdict(failedBuilds: count)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("failed build") })
    }

    @Test func failsIfNoLaunchWasRecorded() {
        let v = verdict(launches: 0)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("no launch") })
    }

    @Test func failsIfMoreThanOneLaunchHappenedSoAnAgentBuildLaunchedBeforeTheFinalCheck() {
        let v = verdict(launches: 2)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("expected 1") })
    }

    @Test func aLaunchAfterTheRequestEndedFailsBecauseTheFinalCheckAlreadyLaunched() {
        // The final check leaves the app open; a closing launch on top of it is the double launch.
        let v = verdict(launches: 1, after: 1)
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("after the request ended") })
    }

    @Test func reportsEveryProblemNotJustTheFirst() {
        let v = verdict([broken(succeeded: true), fixed(succeeded: false)], outcome: "turn_limit", failedBuilds: 0, launches: 0)
        #expect(v.reasons.count >= 4)
    }
}

// MARK: Check indicator

private func indicatorVerdict(_ indicator: AgentE2ECheckIndicator) -> (pass: Bool, reasons: [String]) {
    AgentE2EVerdict.evaluate(builds: [broken(), fixed()], outcome: "succeeded", failedBuilds: 1, launchCount: 1,
                             postRequestLaunches: 0, expectedErrorFile: "ContentView.swift", expectedErrorLine: 7,
                             designGuideReads: 1, docsLookups: 1, events: guidanceEvents, checkIndicator: indicator)
}

@Suite struct AgentE2ECheckIndicatorVerdictTests {
    @Test func aBannerSeenDuringTheFinalCheckAndClearedAfterPasses() {
        let v = indicatorVerdict(AgentE2ECheckIndicator(sawFinalCheck: true, sawDone: true, clearedAfter: true))
        #expect(v.pass, "\(v.reasons)")
    }

    @Test func failsWhenTheFinalCheckNeverShowedTheBanner() {
        let v = indicatorVerdict(AgentE2ECheckIndicator(sawFinalCheck: false, sawDone: true, clearedAfter: true))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("banner") && $0.contains("final check") })
    }

    @Test func failsWhenTheBannerOutlivesTheCheck() {
        let v = indicatorVerdict(AgentE2ECheckIndicator(sawFinalCheck: true, sawDone: true, clearedAfter: false))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("still shown") })
    }

    @Test func failsWhenTheAppLeftOpenNeverSaidDone() {
        let v = indicatorVerdict(AgentE2ECheckIndicator(sawFinalCheck: true, sawDone: false, clearedAfter: true))
        #expect(!v.pass)
        #expect(v.reasons.contains { $0.contains("Done") })
    }
}

@Suite struct AgentE2EScreenshotVerdictTests {
    private let good = AgentE2EScreenshotEvidence(imageBlocks: 1, hasScreenText: true,
                                                  records: [ScreenshotRecord(runId: "app-run-1", bytes: 9, blank: false)])
    private func evaluate(launches: Int, screenshot: AgentE2EScreenshotEvidence?) -> (pass: Bool, reasons: [String]) {
        AgentE2EVerdict.evaluate(
            builds: [AgentE2EBuild(succeeded: false, errorCount: 1, firstErrorFile: "ContentView.swift", firstErrorLine: 7, hasGuest: false),
                     AgentE2EBuild(succeeded: true, errorCount: 0, firstErrorFile: nil, firstErrorLine: nil, hasGuest: true)],
            outcome: "succeeded", failedBuilds: 1, launchCount: launches, postRequestLaunches: 0,
            expectedErrorFile: "ContentView.swift", expectedErrorLine: 7, designGuideReads: 1, docsLookups: 1,
            events: ["read design guide overview", "looked up docs documentation/swiftui/list (x)"], screenshot: screenshot)
    }

    @Test func aScreenshotRunAddsOneExpectedLaunchBeforeTheFinalCheck() {
        #expect(evaluate(launches: 2, screenshot: good).pass)
        #expect(evaluate(launches: 1, screenshot: good).reasons.contains { $0.contains("launch") })
        #expect(evaluate(launches: 3, screenshot: good).reasons.contains { $0.contains("launch") })
    }

    @Test func withoutScreenshotEvidenceOneLaunchIsStillExpected() {
        #expect(evaluate(launches: 1, screenshot: nil).pass)
        #expect(!evaluate(launches: 2, screenshot: nil).pass)
    }

    @Test func badEvidenceFailsTheVerdict() {
        let bad = AgentE2EScreenshotEvidence(imageBlocks: 0, hasScreenText: false, records: nil)
        #expect(evaluate(launches: 2, screenshot: bad).reasons.contains { $0.contains("image block") })
    }
}
