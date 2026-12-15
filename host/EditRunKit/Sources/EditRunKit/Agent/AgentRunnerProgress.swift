import Foundation

extension AgentRunner {
    /// Everything a run counts, so a request paused on a question can continue in a new runner after a relaunch.
    public struct Progress: Codable, Equatable, Sendable {
        public var turns: Int
        public var builds: Int
        public var failedBuilds: Int
        public var askRounds: Int
        public var questionRounds: [QuestionRound]
        public var usage: TokenUsage
        public var knownCostUSD: Double
        public var hasUnpricedTurn: Bool
        public var servedModels: [String]
        public var log: [AgentLogEntry]
        public var lastBuildSucceeded: Bool
        public var dirty: Bool
        public var wallTimeSeconds: Double
        public var runs: Int
        /// How the latest run of the current build went; nil before one, and after a successful build.
        public var lastRun: AgentAppRunOutcome?
        /// Time spent running the app, which `wallTimeSeconds` leaves out.
        public var runningSeconds: Double
        public var designGuideReads: Int
        public var docsLookups: Int
        /// `download_asset` calls made so far, whatever their outcome; the cap counts these.
        public var downloadCalls: Int
        /// `read_page` and `web_search` calls made so far, whatever their outcome; the caps count these.
        public var pageReads: Int
        public var webSearches: Int
        /// `view_attachment` and `add_to_app` calls made so far, whatever their outcome; the caps count these.
        public var attachmentViews: Int
        public var addedToApp: Int
        /// `add_package` calls made so far, whatever their outcome; the cap counts these.
        public var packageAdds: Int
        /// The project's packages as of the last add or remove in this request; empty when there was none.
        public var packages: [PackageRecord]
        /// `run` calls that took a screenshot so far; the cap counts these.
        public var screenshots: Int
        /// Whether the request has changed the project (files, assets, icon, name, packages); an answer needs it false.
        public var changedProject: Bool

        /// `changedProject` defaults to what `dirty` and `builds` already show.
        public init(turns: Int = 0, builds: Int = 0, failedBuilds: Int = 0, askRounds: Int = 0,
                    questionRounds: [QuestionRound] = [], usage: TokenUsage = TokenUsage(), knownCostUSD: Double = 0,
                    hasUnpricedTurn: Bool = false, servedModels: [String] = [], log: [AgentLogEntry] = [],
                    lastBuildSucceeded: Bool = false, dirty: Bool = false, wallTimeSeconds: Double = 0,
                    runs: Int = 0, lastRun: AgentAppRunOutcome? = nil, runningSeconds: Double = 0,
                    designGuideReads: Int = 0, docsLookups: Int = 0, downloadCalls: Int = 0,
                    pageReads: Int = 0, webSearches: Int = 0, attachmentViews: Int = 0, addedToApp: Int = 0,
                    screenshots: Int = 0, packageAdds: Int = 0, packages: [PackageRecord] = [],
                    changedProject: Bool? = nil) {
            self.changedProject = changedProject ?? (dirty || builds > 0)
            self.packageAdds = packageAdds; self.packages = packages
            self.screenshots = screenshots
            self.attachmentViews = attachmentViews; self.addedToApp = addedToApp
            self.pageReads = pageReads; self.webSearches = webSearches
            self.designGuideReads = designGuideReads; self.docsLookups = docsLookups; self.downloadCalls = downloadCalls
            self.runs = runs; self.lastRun = lastRun; self.runningSeconds = runningSeconds
            self.turns = turns; self.builds = builds; self.failedBuilds = failedBuilds; self.askRounds = askRounds
            self.questionRounds = questionRounds; self.usage = usage; self.knownCostUSD = knownCostUSD
            self.hasUnpricedTurn = hasUnpricedTurn; self.servedModels = servedModels; self.log = log
            self.lastBuildSucceeded = lastBuildSucceeded; self.dirty = dirty; self.wallTimeSeconds = wallTimeSeconds
        }

        /// Threads saved before running existed carry no run fields.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            turns = try c.decode(Int.self, forKey: .turns)
            builds = try c.decode(Int.self, forKey: .builds)
            failedBuilds = try c.decode(Int.self, forKey: .failedBuilds)
            askRounds = try c.decode(Int.self, forKey: .askRounds)
            questionRounds = try c.decode([QuestionRound].self, forKey: .questionRounds)
            usage = try c.decode(TokenUsage.self, forKey: .usage)
            knownCostUSD = try c.decode(Double.self, forKey: .knownCostUSD)
            hasUnpricedTurn = try c.decode(Bool.self, forKey: .hasUnpricedTurn)
            servedModels = try c.decode([String].self, forKey: .servedModels)
            log = try c.decode([AgentLogEntry].self, forKey: .log)
            lastBuildSucceeded = try c.decode(Bool.self, forKey: .lastBuildSucceeded)
            dirty = try c.decode(Bool.self, forKey: .dirty)
            wallTimeSeconds = try c.decode(Double.self, forKey: .wallTimeSeconds)
            runs = try c.decodeIfPresent(Int.self, forKey: .runs) ?? 0
            lastRun = try c.decodeIfPresent(AgentAppRunOutcome.self, forKey: .lastRun)
            runningSeconds = try c.decodeIfPresent(Double.self, forKey: .runningSeconds) ?? 0
            designGuideReads = try c.decodeIfPresent(Int.self, forKey: .designGuideReads) ?? 0
            docsLookups = try c.decodeIfPresent(Int.self, forKey: .docsLookups) ?? 0
            downloadCalls = try c.decodeIfPresent(Int.self, forKey: .downloadCalls) ?? 0
            pageReads = try c.decodeIfPresent(Int.self, forKey: .pageReads) ?? 0
            webSearches = try c.decodeIfPresent(Int.self, forKey: .webSearches) ?? 0
            attachmentViews = try c.decodeIfPresent(Int.self, forKey: .attachmentViews) ?? 0
            addedToApp = try c.decodeIfPresent(Int.self, forKey: .addedToApp) ?? 0
            screenshots = try c.decodeIfPresent(Int.self, forKey: .screenshots) ?? 0
            packageAdds = try c.decodeIfPresent(Int.self, forKey: .packageAdds) ?? 0
            packages = try c.decodeIfPresent([PackageRecord].self, forKey: .packages) ?? []
            // Saved before this was tracked: whatever was written, built or added shows the project changed.
            changedProject = try c.decodeIfPresent(Bool.self, forKey: .changedProject)
                ?? (dirty || builds > 0 || packageAdds > 0 || !AgentRequestSummary.changedFiles(in: log).isEmpty)
        }
    }
}
