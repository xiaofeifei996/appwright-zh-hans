import Foundation

/// What one chat request did, kept with the thread for the history view.
public struct AgentRequestSummary: Codable, Equatable, Sendable {
    public var index: Int
    /// What the user typed. The history view shows this, not the message at `firstMessageIndex`, which also
    /// carries the handmade-edit prefix, the file list and any undo note.
    public var prompt: String
    /// Index in `AgentThread.messages` of the user message this request appended. Bookkeeping only: don't render it.
    public var firstMessageIndex: Int
    public var outcome: String
    public var outcomeDetail: String?
    public var usage: TokenUsage
    public var costUSD: Double?
    public var filesChanged: [String]
    public var log: [AgentLogEntry]
    public var startedAt: Date
    public var wallTimeSeconds: Double
    /// Question rounds the agent asked during the request; nil when it asked none (and in older files).
    public var questions: [QuestionRound]?
    /// Runs of the app during the request (including the final check); nil when there were none.
    public var runs: [AgentAppRunSummary]?
    /// Design guide topics read and Apple docs lookups made during the request; nil in older files.
    public var designGuideReads: Int?
    public var docsLookups: Int?
    /// Kept downloads and written assets during the request; nil when there were none (and in older files).
    public var downloads: [AssetDownloadRecord]?
    public var assetsWritten: [AssetWriteRecord]?
    /// Pages read and searches run during the request; nil when there were none (and in older files).
    public var webReads: [WebReadRecord]?
    public var webSearches: [WebSearchRecord]?
    /// Files the user attached to the request's message; nil when there were none (and in older files).
    public var attachments: [AttachmentRef]?
    /// The agent checkpoint taken when the request started. When the request changed the project it also holds the
    /// project as the request left it (see `AgentSnapshotStore.recordEnd`). Nil for requests saved before it existed.
    public var snapshotID: Int?
    /// The latest fresh-context review of the request; nil when it was never reviewed. A new review replaces it.
    public var review: AgentReview?
    /// What the reviews a new Review run replaced cost, so the chat total still counts them; nil when none was replaced
    /// (and in older files). `replacedReviewCostUnknown` is set when a replaced review had no known cost.
    public var replacedReviewCostUSD: Double?
    public var replacedReviewCostUnknown: Bool?

    public init(index: Int, prompt: String, firstMessageIndex: Int, outcome: String, outcomeDetail: String?,
                usage: TokenUsage, costUSD: Double?, filesChanged: [String], log: [AgentLogEntry],
                startedAt: Date, wallTimeSeconds: Double, questions: [QuestionRound]? = nil,
                runs: [AgentAppRunSummary]? = nil, designGuideReads: Int? = nil, docsLookups: Int? = nil,
                downloads: [AssetDownloadRecord]? = nil, assetsWritten: [AssetWriteRecord]? = nil,
                webReads: [WebReadRecord]? = nil, webSearches: [WebSearchRecord]? = nil,
                attachments: [AttachmentRef]? = nil, snapshotID: Int? = nil, review: AgentReview? = nil,
                replacedReviewCostUSD: Double? = nil, replacedReviewCostUnknown: Bool? = nil) {
        self.replacedReviewCostUSD = replacedReviewCostUSD; self.replacedReviewCostUnknown = replacedReviewCostUnknown
        self.review = review
        self.snapshotID = snapshotID
        self.attachments = attachments
        self.webReads = webReads; self.webSearches = webSearches
        self.downloads = downloads; self.assetsWritten = assetsWritten
        self.questions = questions; self.runs = runs
        self.designGuideReads = designGuideReads; self.docsLookups = docsLookups
        self.index = index; self.prompt = prompt; self.firstMessageIndex = firstMessageIndex
        self.outcome = outcome; self.outcomeDetail = outcomeDetail; self.usage = usage; self.costUSD = costUSD
        self.filesChanged = filesChanged; self.log = log; self.startedAt = startedAt
        self.wallTimeSeconds = wallTimeSeconds
    }
}

/// A request that stopped to wait for the user, kept with the thread so a relaunch can pick it up where it stopped.
/// The messages before `firstMessageIndex` belong to earlier requests; the thread's last message is the assistant message
/// the request paused after: an `ask_user` call (`.answer`), a `run` call (`.run`) or the closing text (`.finalCheck`).
public struct AgentPendingRequest: Codable, Equatable, Sendable {
    public var index: Int
    public var prompt: String
    public var firstMessageIndex: Int
    public var startedAt: Date
    public var progress: AgentRunner.Progress
    /// What the request waits for. Records written before runs could pause carry no key and wait for an answer.
    public var waitingFor: AgentPause
    public var snapshotID: Int?

    public init(index: Int, prompt: String, firstMessageIndex: Int, startedAt: Date, progress: AgentRunner.Progress,
                waitingFor: AgentPause = .answer, snapshotID: Int? = nil) {
        self.snapshotID = snapshotID
        self.index = index; self.prompt = prompt; self.firstMessageIndex = firstMessageIndex
        self.startedAt = startedAt; self.progress = progress; self.waitingFor = waitingFor
    }

    private enum CodingKeys: String, CodingKey { case index, prompt, firstMessageIndex, startedAt, progress, waitingFor, snapshotID }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decode(Int.self, forKey: .index)
        prompt = try c.decode(String.self, forKey: .prompt)
        firstMessageIndex = try c.decode(Int.self, forKey: .firstMessageIndex)
        startedAt = try c.decode(Date.self, forKey: .startedAt)
        progress = try c.decode(AgentRunner.Progress.self, forKey: .progress)
        waitingFor = try c.decodeIfPresent(AgentPause.self, forKey: .waitingFor) ?? .answer
        snapshotID = try c.decodeIfPresent(Int.self, forKey: .snapshotID)
    }

    /// An answer is the default, so it is left out and files for it stay as they were.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(index, forKey: .index)
        try c.encode(prompt, forKey: .prompt)
        try c.encode(firstMessageIndex, forKey: .firstMessageIndex)
        try c.encode(startedAt, forKey: .startedAt)
        try c.encode(progress, forKey: .progress)
        if waitingFor != .answer { try c.encode(waitingFor, forKey: .waitingFor) }
        try c.encodeIfPresent(snapshotID, forKey: .snapshotID)
    }
}

/// The request `send` has started and not yet closed out, saved with the prompt itself. A relaunch that finds it
/// (and no pending record) knows the request was cut short: the chat shows it as interrupted instead of losing it.
public struct AgentOpenRequest: Codable, Equatable, Sendable {
    public var index: Int
    /// What the user typed, without the file list and change notes `send` adds to the message.
    public var prompt: String
    public var firstMessageIndex: Int
    public var startedAt: Date
    public var snapshotID: Int?
    /// The cost already spent when the request was picked up again from saved progress (Retry); nil when it started
    /// fresh, and in older files. An interrupted request's summary carries it instead of an unknown cost.
    public var knownCostUSD: Double?
    public var hasUnpricedTurn: Bool?
    /// The cost of reviews the request had before Retry took its failed summary back out (see `AgentRequestSummary`'s
    /// fields of the same names); the retried request's summary carries it on.
    public var replacedReviewCostUSD: Double?
    public var replacedReviewCostUnknown: Bool?

    public init(index: Int, prompt: String, firstMessageIndex: Int, startedAt: Date, snapshotID: Int? = nil,
                knownCostUSD: Double? = nil, hasUnpricedTurn: Bool? = nil,
                replacedReviewCostUSD: Double? = nil, replacedReviewCostUnknown: Bool? = nil) {
        self.replacedReviewCostUSD = replacedReviewCostUSD; self.replacedReviewCostUnknown = replacedReviewCostUnknown
        self.knownCostUSD = knownCostUSD; self.hasUnpricedTurn = hasUnpricedTurn
        self.index = index; self.prompt = prompt; self.firstMessageIndex = firstMessageIndex; self.startedAt = startedAt
        self.snapshotID = snapshotID
    }
}

/// The persisted chat for one project (`agent/thread.json`). The messages are exactly what was sent.
public struct AgentThread: Equatable, Sendable {
    public static let currentSchema = 1

    public var schema: Int
    /// Fixed from the first request on (thinking blocks are tied to the model that wrote them). Until then, an
    /// empty thread's model may be re-picked (`AgentChat.pickModel`).
    public var model: String
    /// Who serves `model`. Threads saved before providers existed are Anthropic's.
    public var provider: ModelProvider
    public var messages: [AgentMessage]
    public var requests: [AgentRequestSummary]
    /// Hashes of the project files at the end of the last request (or undo); nil before the first.
    public var baselineHashes: [String: String]?
    /// The current context size: `input + cacheRead + cacheWrite` of the most recent turn.
    public var contextTokens: Int
    /// The number the next snapshot gets.
    public var nextSnapshot: Int
    /// Set only while a request waits for the user: for answers, or to be back in the foreground.
    public var pendingRequest: AgentPendingRequest?
    /// The request in flight, from the moment its prompt is saved until its summary is. Nil in threads saved before it
    /// existed; `AgentChat.load` infers it for a first request that left messages and no summary.
    public var openRequest: AgentOpenRequest?
    /// The system prompt and tools this thread's requests replay; nil in threads saved before they were frozen.
    public var prefix: AgentPrefix?
    /// The build settings the agent was last told about (in the frozen prompt, a note, or its own tool call). Nil in
    /// threads saved before it existed, which were written for the defaults.
    public var buildSettings: BuildSettings?
    /// Set once a request in this thread needed the API to drop thinking blocks it couldn't verify; every later
    /// request then asks for that up front. False in threads saved before it existed.
    public var dropsMismatchedThinking: Bool
    /// The latest request, when it ended on an API error and can be resumed from the saved messages (Retry).
    /// Cleared by anything that moves the conversation on: a new message, an undo, a restore.
    public var failedRequest: AgentFailedRequest?

    public init(schema: Int = AgentThread.currentSchema, model: String, provider: ModelProvider = .anthropic, messages: [AgentMessage] = [],
                requests: [AgentRequestSummary] = [], baselineHashes: [String: String]? = nil,
                contextTokens: Int = 0, nextSnapshot: Int = 0, pendingRequest: AgentPendingRequest? = nil,
                prefix: AgentPrefix? = nil, dropsMismatchedThinking: Bool = false,
                openRequest: AgentOpenRequest? = nil, failedRequest: AgentFailedRequest? = nil) {
        self.openRequest = openRequest; self.failedRequest = failedRequest
        self.pendingRequest = pendingRequest; self.prefix = prefix; self.dropsMismatchedThinking = dropsMismatchedThinking
        self.schema = schema; self.model = model; self.provider = provider; self.messages = messages; self.requests = requests
        self.baselineHashes = baselineHashes; self.contextTokens = contextTokens; self.nextSnapshot = nextSnapshot
    }

    public static func new(model: String, provider: ModelProvider = .anthropic) -> AgentThread {
        AgentThread(model: model, provider: provider)
    }

    /// Adds user text while keeping roles alternating: it joins a trailing user message as an extra
    /// text block (after any tool results) and otherwise becomes a new user message.
    public func appendingUserText(_ text: String) -> AgentThread { appendingUserContent([.text(text)]) }

    /// Like `appendingUserText` for several blocks, which keep their order: tool results first (the API rejects text
    /// before them), then whatever is added.
    public func appendingUserContent(_ blocks: [ContentBlock]) -> AgentThread {
        var copy = self
        if let last = messages.last, last.role == .user {
            copy.messages[messages.count - 1] = AgentMessage(role: .user, content: last.content + blocks)
        } else {
            copy.messages.append(AgentMessage(role: .user, content: blocks))
        }
        return copy
    }
}

extension Array where Element == AgentMessage {
    /// The attachments the message at `index` carries, in order; nil when it carries none or there is no such message.
    func attachments(inMessageAt index: Int) -> [AttachmentRef]? {
        guard indices.contains(index) else { return nil }
        let refs = self[index].content.compactMap { block -> AttachmentRef? in
            if case .attachment(let ref) = block { ref } else { nil }
        }
        return refs.isEmpty ? nil : refs
    }
}

extension AgentThread {
    /// `told` advanced by the `set_build_setting` calls the agent made from `index` on that succeeded, in order. A
    /// refused or invalid call changed nothing, so it isn't counted.
    static func settings(afterAgentChangesIn messages: [AgentMessage], from index: Int, startingWith told: BuildSettings) -> BuildSettings {
        let tail = messages.dropFirst(max(index, 0))
        let failed = Set(tail.flatMap(\.content).compactMap { block -> String? in
            if case .toolResult(let id, _, true, _, _) = block { id } else { nil }
        })
        var settings = told
        for case .toolUse(let id, AgentTools.setBuildSettingName, let input, _) in tail.flatMap(\.content) where !failed.contains(id) {
            guard case .object(let members)? = input,
                  let key = members.first(where: { $0.key == "key" })?.value.stringValue.flatMap(BuildSettings.Key.init(rawValue:)),
                  let value = members.first(where: { $0.key == "value" })?.value.stringValue,
                  let updated = try? settings.setting(key, to: value) else { continue }
            settings = updated
        }
        return settings
    }
}
