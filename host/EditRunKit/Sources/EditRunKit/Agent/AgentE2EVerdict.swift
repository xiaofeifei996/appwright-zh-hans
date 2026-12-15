import Foundation

/// What `-agent-e2e` records about one build the agent ran.
public struct AgentE2EBuild: Codable, Equatable, Sendable {
    public let succeeded: Bool
    public let errorCount: Int
    public let firstErrorFile: String?
    public let firstErrorLine: Int?
    /// A guest IPA was packaged.
    public let hasGuest: Bool
    /// The build reused the last linked executable and only repackaged. Nil when the build's record doesn't say.
    public let compileSkipped: Bool?
    /// The package modules the build compiled (reused ones aren't listed). Nil when the build's record doesn't say.
    public let compiledPackages: [String]?

    public init(succeeded: Bool, errorCount: Int, firstErrorFile: String?, firstErrorLine: Int?, hasGuest: Bool,
                compileSkipped: Bool? = nil, compiledPackages: [String]? = nil) {
        self.succeeded = succeeded; self.errorCount = errorCount
        self.firstErrorFile = firstErrorFile; self.firstErrorLine = firstErrorLine; self.hasGuest = hasGuest
        self.compileSkipped = compileSkipped; self.compiledPackages = compiledPackages
    }
}

/// What the asset script's run left behind: the files found in the packaged guest `.app` against the ones the
/// script wrote or downloaded, and the request's download and write records from `agent.json`.
public struct AgentE2EAssetEvidence: Codable, Equatable, Sendable {
    public let packagedFiles: [String: Data]
    public let expectedFiles: [String: Data]
    public let downloads: [AssetDownloadRecord]
    public let expectedDownloads: [AssetDownloadRecord]
    public let assetsWritten: [AssetWriteRecord]

    public init(packagedFiles: [String: Data], expectedFiles: [String: Data], downloads: [AssetDownloadRecord],
                expectedDownloads: [AssetDownloadRecord], assetsWritten: [AssetWriteRecord]) {
        self.packagedFiles = packagedFiles; self.expectedFiles = expectedFiles; self.downloads = downloads
        self.expectedDownloads = expectedDownloads; self.assetsWritten = assetsWritten
    }
}

/// What `-agent-e2e` saw of the agent-check banner (`GuestLauncher.agentCheck`) around the final check.
public struct AgentE2ECheckIndicator: Codable, Equatable, Sendable {
    /// The banner was up, as a final check, while the final check ran.
    public let sawFinalCheck: Bool
    /// The healthy final check that left the app open handed over with Done.
    public let sawDone: Bool
    /// Nothing was shown once the check and its Done hold were over.
    public let clearedAfter: Bool

    public init(sawFinalCheck: Bool, sawDone: Bool, clearedAfter: Bool) {
        self.sawFinalCheck = sawFinalCheck; self.sawDone = sawDone; self.clearedAfter = clearedAfter
    }

    var reasons: [String] {
        var reasons: [String] = []
        if !sawFinalCheck { reasons.append("the agent-check banner never appeared during the final check") }
        if !sawDone { reasons.append("the final check left the app open but the banner never said Done") }
        if !clearedAfter { reasons.append("the agent-check banner was still shown after the check ended") }
        return reasons
    }
}

/// Pass/fail for `-agent-e2e`: the scripted agent writes a type error, builds, fixes it, builds, and ends the turn.
/// Exactly two builds, exactly one failed build, a successful run, and exactly one launch: the final check's.
/// `postRequestLaunches` counts launches the chat asked for after the request ended: the final check leaves the app
/// open, so it must be 0 (anything else is the old double launch).
/// The script also reads the design guide's `overview` and looks up `documentation/swiftui/list` (a stub fetcher serves
/// it) before its first write: `agent.json` must count one of each and the progress events must show both.
/// With `assets` evidence the script continues past the fix: it writes `data.json`, downloads `tiny.png`, builds, then
/// rewrites `data.json` and builds again. That makes four builds; the third compiles, the fourth must skip the
/// compile and only repackage, and the packaged `.app` must hold both assets with the exact bytes.
public enum AgentE2EVerdict {
    public static let expectedBuilds = 2
    public static let expectedBuildsWithAssets = 4
    public static let expectedAssetWrites = 2
    public static let guideEvent = "read design guide overview"
    public static let docsEventPrefix = "looked up docs documentation/swiftui/list"

    public static func evaluate(builds: [AgentE2EBuild], outcome: String, failedBuilds: Int, launchCount: Int,
                                postRequestLaunches: Int,
                                expectedErrorFile: String, expectedErrorLine: Int,
                                designGuideReads: Int?, docsLookups: Int?,
                                webReads: Int? = 1, webSearches: Int? = 1,
                                events: [String],
                                assets: AgentE2EAssetEvidence? = nil,
                                checkIndicator: AgentE2ECheckIndicator? = nil,
                                liveProgress: AgentE2ELiveProgress? = nil,
                                attachments: AgentE2EAttachmentEvidence? = nil,
                                screenshot: AgentE2EScreenshotEvidence? = nil,
                                packages: AgentE2EPackageEvidence? = nil,
                                resources: AgentE2EResourcesEvidence? = nil) -> (pass: Bool, reasons: [String]) {
        var reasons: [String] = []
        let base = packages != nil ? AgentE2EPackageEvidence.expectedBuilds : assets == nil ? expectedBuilds : expectedBuildsWithAssets
        let expected = base + (resources != nil ? AgentE2EResourcesEvidence.extraBuilds : 0)
        if builds.count != expected {
            reasons.append("\(builds.count) builds ran, expected \(expected)")
        }
        if let first = builds.first {
            if first.succeeded { reasons.append("build 1 succeeded but contains a type error") }
            if first.errorCount != 1 { reasons.append("build 1 reported \(first.errorCount) errors, expected 1") }
            if first.firstErrorFile != expectedErrorFile || first.firstErrorLine != expectedErrorLine {
                reasons.append("build 1 error mapped to \(first.firstErrorFile ?? "no file"):\(first.firstErrorLine.map(String.init) ?? "?"), expected \(expectedErrorFile):\(expectedErrorLine)")
            }
            if first.hasGuest { reasons.append("build 1 packaged a guest despite the error") }
        }
        if builds.count > 1 {
            let second = builds[1]
            if !second.succeeded { reasons.append("build 2 failed") }
            if !second.hasGuest { reasons.append("build 2 packaged no guest") }
        }
        if outcome != "succeeded" { reasons.append("the run ended \(outcome), expected succeeded") }
        if failedBuilds != 1 { reasons.append("\(failedBuilds) failed builds counted, expected 1") }
        if postRequestLaunches > 0 {
            reasons.append("\(postRequestLaunches) launches after the request ended: the final check had already launched the app")
        }
        if designGuideReads != 1 || docsLookups != 1 {
            reasons.append("agent.json counted \(designGuideReads.map(String.init) ?? "no") design guide reads and \(docsLookups.map(String.init) ?? "no") docs lookups, expected 1 and 1")
        }
        if webReads != 1 || webSearches != 1 {
            reasons.append("agent.json counted \(webReads.map(String.init) ?? "no") page reads and \(webSearches.map(String.init) ?? "no") web searches, expected 1 and 1")
        }
        if !events.contains(guideEvent) { reasons.append("the progress log has no \"\(guideEvent)\" row") }
        if !events.contains(where: { $0.hasPrefix(docsEventPrefix) }) { reasons.append("the progress log has no docs lookup row for documentation/swiftui/list") }
        // A scripted screenshot run launches the app once before the final check does.
        let expectedLaunches = screenshot == nil ? 1 : 2
        if launchCount == 0 { reasons.append("no launch was recorded") }
        else if launchCount != expectedLaunches {
            reasons.append("\(launchCount) launches, expected \(expectedLaunches) (the final check\(screenshot == nil ? "" : " and the screenshot run")): an agent build launched before it")
        }
        if let assets { reasons += assetReasons(builds: builds, assets: assets, extraWrites: resources != nil ? AgentE2EResourcesEvidence.writtenNames : []) }
        if let checkIndicator { reasons += checkIndicator.reasons }
        if let liveProgress { reasons += liveProgress.reasons }
        if let attachments { reasons += attachments.reasons }
        if let screenshot { reasons += screenshot.reasons }
        if let packages { reasons += packages.reasons + packageBuildReasons(builds) }
        if let resources { reasons += resources.reasons + resourceBuildReasons(builds) }
        return (reasons.isEmpty, reasons)
    }

    /// Build 5 is the first with packages, so it compiles them; build 6 changes only the app, so it compiles none (or skips).
    private static func packageBuildReasons(_ builds: [AgentE2EBuild]) -> [String] {
        guard builds.count >= AgentE2EPackageEvidence.expectedBuilds else { return [] }
        var reasons: [String] = []
        if builds[4].compiledPackages?.isEmpty != false {
            reasons.append("build 5 added packages but compiled no packages (\(describe(builds[4].compiledPackages)))")
        }
        let last = builds[5]
        if last.compileSkipped != true && last.compiledPackages?.isEmpty != true {
            reasons.append("build 6 changed only the app but compiled packages (\(describe(last.compiledPackages))) and didn't skip the compile")
        }
        return reasons
    }

    /// Build 7 edits only the app (folder asset and catalog), so it compiles no packages; build 8 adds GreetKit and compiles it.
    private static func resourceBuildReasons(_ builds: [AgentE2EBuild]) -> [String] {
        let first = AgentE2EPackageEvidence.expectedBuilds
        guard builds.count == first + AgentE2EResourcesEvidence.extraBuilds else { return [] }
        var reasons: [String] = []
        let seventh = builds[first], eighth = builds[first + 1]
        if !seventh.succeeded { reasons.append("build 7 (folder asset and catalog) failed") }
        else if seventh.compiledPackages?.isEmpty != true { reasons.append("build 7 changed only the app but compiled packages (\(describe(seventh.compiledPackages)))") }
        if !eighth.succeeded { reasons.append("build 8 (GreetKit) failed") }
        else if eighth.compiledPackages?.contains(AgentE2EResourcesEvidence.packageName) != true {
            reasons.append("build 8 added GreetKit but didn't compile it (\(describe(eighth.compiledPackages)))")
        }
        return reasons
    }

    private static func describe(_ names: [String]?) -> String { names.map { $0.isEmpty ? "none" : $0.joined(separator: ", ") } ?? "unreadable" }

    private static func assetReasons(builds: [AgentE2EBuild], assets: AgentE2EAssetEvidence, extraWrites: [String]) -> [String] {
        var reasons: [String] = []
        if builds.count >= expectedBuildsWithAssets {
            if builds[2].compileSkipped != false {
                reasons.append("build 3 changed sources, so compileSkipped must be false, was \(describe(builds[2].compileSkipped))")
            }
            if builds[3].compileSkipped != true {
                reasons.append("build 4 changed only an asset, so compileSkipped must be true, was \(describe(builds[3].compileSkipped))")
            }
        }
        for name in assets.expectedFiles.keys.sorted() {
            guard let found = assets.packagedFiles[name] else {
                reasons.append("\(name) is missing from the packaged .app")
                continue
            }
            if found != assets.expectedFiles[name] {
                reasons.append("\(name) in the packaged .app has \(found.count) bytes that differ from the expected \(assets.expectedFiles[name]?.count ?? 0)")
            }
        }
        if assets.downloads != assets.expectedDownloads {
            reasons.append("agent.json downloads were \(assets.downloads.map { "\($0.name)@\($0.host)" }), expected \(assets.expectedDownloads.map { "\($0.name)@\($0.host)" })")
        }
        let expectedWrites = (["data.json", "data.json"] + extraWrites).sorted()
        if assets.assetsWritten.map(\.name).sorted() != expectedWrites {
            reasons.append("agent.json assetsWritten was \(assets.assetsWritten.map(\.name)), expected \(expectedWrites)")
        }
        return reasons
    }

    private static func describe(_ flag: Bool?) -> String { flag.map(String.init) ?? "unreadable" }
}
