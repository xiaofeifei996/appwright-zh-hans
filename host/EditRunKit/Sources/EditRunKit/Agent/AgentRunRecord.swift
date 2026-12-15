import Foundation

/// `agent.json`: what one agent run did. Holds no secrets: the key never reaches this type.
public struct AgentRunRecord: Codable, Equatable, Sendable {
    public static let currentSchema = 1

    public struct File: Codable, Equatable, Sendable {
        public let name: String
        public let contents: String
        public init(name: String, contents: String) { self.name = name; self.contents = contents }
    }

    public let schema: Int
    public let prompt: String
    public let model: String
    public let servedModels: [String]
    public let turns: Int
    public let builds: Int
    public let failedBuilds: Int
    public let outcome: String
    public let outcomeDetail: String?
    public let usage: TokenUsage
    public let estimatedCostUSD: Double?
    public let wallTimeSeconds: Double
    public let files: [File]
    /// Index of the request in its chat thread (`AgentRequestSummary.index`); nil for a one-shot Stage 4 run.
    public let threadRequest: Int?
    /// Question rounds the agent asked (`asked` questions, `answered` by the user rather than left to it); nil if none.
    public let questions: [QuestionRound]?
    /// The runs of the app the agent made (including the final check); nil if none.
    public let runs: [AgentAppRunSummary]?
    /// Design guide topics the agent read, and Apple docs pages it looked up (failed lookups count); nil in older files.
    public let designGuideReads: Int?
    public let docsLookups: Int?
    /// Files the agent downloaded and kept, and non-Swift files it wrote; nil when none (and in older files).
    public let downloads: [AssetDownloadRecord]?
    public let assetsWritten: [AssetWriteRecord]?
    /// The chat this request belongs to, and its title when the record was written; nil in older files and one-shot runs.
    /// Not a schema bump: readers that don't know the keys ignore them.
    public private(set) var chatID: UUID?
    public private(set) var chatTitle: String?
    /// Network domains the agent asked for and whether the user allowed each; nil when it asked for none (and in older files).
    public let networkRequests: [NetworkRequestRecord]?
    /// Web pages the agent read and searches it ran; nil when none (and in older files). Not a schema bump.
    public let webReads: [WebReadRecord]?
    public let webSearches: [WebSearchRecord]?
    /// Files the user attached to the request's message, and the attachments the agent copied into the app; nil when
    /// none (and in older files). Not a schema bump.
    public let attachments: [AttachmentRef]?
    public let addedToApp: [AddedToAppRecord]?
    /// The screenshots the agent took of its app (blank frames included, marked); nil when none (and in older files).
    /// The images stay in the run's records folder. Not a schema bump.
    public let screenshots: [ScreenshotRecord]?
    /// The project's Swift packages (dependencies included) as of the last add or remove in the request; nil when it
    /// made none (and in older files). Not a schema bump.
    public let packages: [PackageRecord]?

    public init(prompt: String, model: String, servedModels: [String], turns: Int, builds: Int, failedBuilds: Int,
                outcome: String, outcomeDetail: String?, usage: TokenUsage, estimatedCostUSD: Double?,
                wallTimeSeconds: Double, files: [File], threadRequest: Int? = nil, questions: [QuestionRound]? = nil,
                runs: [AgentAppRunSummary]? = nil, designGuideReads: Int? = nil, docsLookups: Int? = nil,
                downloads: [AssetDownloadRecord]? = nil, assetsWritten: [AssetWriteRecord]? = nil,
                chatID: UUID? = nil, chatTitle: String? = nil, networkRequests: [NetworkRequestRecord]? = nil,
                webReads: [WebReadRecord]? = nil, webSearches: [WebSearchRecord]? = nil,
                attachments: [AttachmentRef]? = nil, addedToApp: [AddedToAppRecord]? = nil,
                screenshots: [ScreenshotRecord]? = nil, packages: [PackageRecord]? = nil) {
        self.packages = packages
        self.screenshots = screenshots
        self.attachments = attachments; self.addedToApp = addedToApp
        self.webReads = webReads; self.webSearches = webSearches
        self.networkRequests = networkRequests
        self.chatID = chatID; self.chatTitle = chatTitle
        self.downloads = downloads; self.assetsWritten = assetsWritten
        self.questions = questions; self.runs = runs
        self.designGuideReads = designGuideReads; self.docsLookups = docsLookups
        self.schema = Self.currentSchema
        self.prompt = prompt; self.model = model; self.servedModels = servedModels
        self.turns = turns; self.builds = builds; self.failedBuilds = failedBuilds
        self.outcome = outcome; self.outcomeDetail = outcomeDetail
        self.usage = usage; self.estimatedCostUSD = estimatedCostUSD
        self.wallTimeSeconds = wallTimeSeconds; self.files = files; self.threadRequest = threadRequest
    }

    /// This record with the chat's id and title set (the title lands after the request that produced the record).
    public func settingChat(id: UUID?, title: String?) -> AgentRunRecord {
        var copy = self
        copy.chatID = id; copy.chatTitle = title
        return copy
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) throws -> AgentRunRecord {
        try JSONDecoder().decode(AgentRunRecord.self, from: data)
    }
}

/// One kept download, as stored in `agent.json` and the thread: where it came from and what it became.
public struct AssetDownloadRecord: Codable, Equatable, Sendable {
    public let host: String
    public let bytes: Int
    public let name: String
    public init(host: String, bytes: Int, name: String) { self.host = host; self.bytes = bytes; self.name = name }

    /// The downloads in a log, in order; nil when there were none.
    static func records(in log: [AgentLogEntry]) -> [AssetDownloadRecord]? {
        let found = log.compactMap { entry -> AssetDownloadRecord? in
            if case .assetDownloaded(let name, let bytes, let host) = entry.kind { AssetDownloadRecord(host: host, bytes: bytes, name: name) } else { nil }
        }
        return found.isEmpty ? nil : found
    }
}

/// One attachment the agent copied into the app, and the asset it became.
public struct AddedToAppRecord: Codable, Equatable, Sendable {
    public let attachment: String
    public let asset: String
    public init(attachment: String, asset: String) { self.attachment = attachment; self.asset = asset }

    static func records(in log: [AgentLogEntry]) -> [AddedToAppRecord]? {
        let found = log.compactMap { entry -> AddedToAppRecord? in
            if case .addedToApp(let attachment, let asset, _) = entry.kind { AddedToAppRecord(attachment: attachment, asset: asset) } else { nil }
        }
        return found.isEmpty ? nil : found
    }
}

/// One `write_asset` call that landed.
public struct AssetWriteRecord: Codable, Equatable, Sendable {
    public let name: String
    public let bytes: Int
    public init(name: String, bytes: Int) { self.name = name; self.bytes = bytes }

    static func records(in log: [AgentLogEntry]) -> [AssetWriteRecord]? {
        let found = log.compactMap { entry -> AssetWriteRecord? in
            if case .assetWritten(let name, let bytes, _, _) = entry.kind { AssetWriteRecord(name: name, bytes: bytes) } else { nil }
        }
        return found.isEmpty ? nil : found
    }
}

/// One `request_network_access` call, as stored in `agent.json` and the thread's summaries.
public struct NetworkRequestRecord: Codable, Equatable, Sendable {
    public let domain: String
    public let approved: Bool
    public init(domain: String, approved: Bool) { self.domain = domain; self.approved = approved }

    /// The settled requests in a log, in order; nil when there were none.
    static func records(in log: [AgentLogEntry]) -> [NetworkRequestRecord]? {
        let found = log.compactMap { entry -> NetworkRequestRecord? in
            if case .networkAccess(let domain, let approved) = entry.kind { NetworkRequestRecord(domain: domain, approved: approved) } else { nil }
        }
        return found.isEmpty ? nil : found
    }
}

/// One `read_page` call that returned text, as stored in `agent.json` and the thread's summaries.
public struct WebReadRecord: Codable, Equatable, Sendable {
    public let url: String
    /// The slice as the feed names it: outline, section 3, “query” or links.
    public let slice: String
    /// The text that reached the model.
    public let bytes: Int
    public init(url: String, slice: String, bytes: Int) { self.url = url; self.slice = slice; self.bytes = bytes }

    static func records(in log: [AgentLogEntry]) -> [WebReadRecord]? {
        let found = log.compactMap { entry -> WebReadRecord? in
            if case .readPage(let url, _, _, let slice, let bytes) = entry.kind { WebReadRecord(url: url, slice: slice.label, bytes: bytes) } else { nil }
        }
        return found.isEmpty ? nil : found
    }
}

/// One `web_search` call that returned results (possibly none).
public struct WebSearchRecord: Codable, Equatable, Sendable {
    public let query: String
    public let results: Int
    public init(query: String, results: Int) { self.query = query; self.results = results }

    static func records(in log: [AgentLogEntry]) -> [WebSearchRecord]? {
        let found = log.compactMap { entry -> WebSearchRecord? in
            if case .searchedWeb(let query, let results) = entry.kind { WebSearchRecord(query: query, results: results) } else { nil }
        }
        return found.isEmpty ? nil : found
    }
}
