import Foundation

extension AgentRunner {
    public struct Caps: Equatable, Sendable {
        public var maxTurns: Int
        public var maxFailedBuilds: Int
        /// Rounds of `ask_user` one request may use; a further ask gets an error telling the model to decide.
        public var maxAskRounds: Int
        /// Runs of the app (the final check counts) one request may use.
        public var maxRuns: Int
        /// `apple_docs` lookups (failed ones count) one request may use; a further one gets an error telling the model to decide.
        public var maxDocsLookups: Int
        /// `download_asset` calls (rejected and failed ones count) one request may use.
        public var maxDownloads: Int
        /// `request_network_access` calls that reach the user, in one request; a further one gets an error.
        public var maxNetworkRequests: Int
        /// `read_page` calls (failed ones and repeats count) one request may use.
        public var maxPageReads: Int
        /// `web_search` calls (failed ones count) one request may use.
        public var maxWebSearches: Int
        /// `view_attachment` calls (failed ones count) one request may use.
        public var maxAttachmentViews: Int
        /// `add_to_app` calls (failed ones count) one request may use.
        public var maxAddToApp: Int
        /// `add_package` calls (rejected and failed ones count) one request may use.
        public var maxPackageAdds: Int
        /// `run` calls with `screenshot: true` one request may use; a further one runs without a capture and says so.
        public var maxScreenshots: Int
        public init(maxTurns: Int = 40, maxFailedBuilds: Int = 4, maxAskRounds: Int = 3, maxRuns: Int = 5,
                    maxDocsLookups: Int = 6, maxDownloads: Int = AssetLimits.maxDownloadsPerRequest,
                    maxNetworkRequests: Int = 6, maxPageReads: Int = AgentTools.maxPageReads,
                    maxWebSearches: Int = AgentTools.maxWebSearches,
                    maxAttachmentViews: Int = AgentTools.maxAttachmentViews, maxAddToApp: Int = AgentTools.maxAddToApp,
                    maxScreenshots: Int = ScreenshotResult.defaultLimit,
                    maxPackageAdds: Int = AgentTools.maxPackageAdds) {
            self.maxPackageAdds = maxPackageAdds
            self.maxScreenshots = maxScreenshots
            self.maxAttachmentViews = maxAttachmentViews; self.maxAddToApp = maxAddToApp
            self.maxPageReads = maxPageReads; self.maxWebSearches = maxWebSearches
            self.maxDocsLookups = maxDocsLookups; self.maxDownloads = maxDownloads
            self.maxNetworkRequests = maxNetworkRequests
            self.maxTurns = maxTurns; self.maxFailedBuilds = maxFailedBuilds; self.maxAskRounds = maxAskRounds
            self.maxRuns = maxRuns
        }
    }
}
