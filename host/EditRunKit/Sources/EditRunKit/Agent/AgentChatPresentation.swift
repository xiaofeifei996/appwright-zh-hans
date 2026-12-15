import Foundation

/// Text for the chat sheet's header.
public enum AgentChatPresentation {
    /// "Opus 5.5 · 12k tokens": the thread's fixed model and its current context size (left out while it's 0).
    public static func headerSubtitle(model: String, provider: ModelProvider = .anthropic, contextTokens: Int) -> String {
        headerSubtitle(modelName: ModelMetadataTable.resolve(provider: provider, id: model).displayName, provider: provider,
                       contextTokens: contextTokens)
    }

    /// The subtitle with the chat's cost so far after the tokens: "Opus 5.5 · 48k tokens · $0.42".
    public static func headerSubtitle(model: String, provider: ModelProvider = .anthropic, contextTokens: Int,
                                      cost: ChatCostTotal) -> String {
        headerSubtitle(modelName: ModelMetadataTable.resolve(provider: provider, id: model).displayName, provider: provider,
                       contextTokens: contextTokens, cost: cost)
    }

    public static func headerSubtitle(modelName name: String, provider: ModelProvider = .anthropic, contextTokens: Int,
                                      cost: ChatCostTotal) -> String {
        [headerSubtitle(modelName: name, provider: provider, contextTokens: contextTokens), cost.subtitlePart]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// The same, for a model name already resolved (with what its provider's list says). Anthropic, the default, goes
    /// unnamed; any other provider is named before the model.
    public static func headerSubtitle(modelName name: String, provider: ModelProvider = .anthropic, contextTokens: Int) -> String {
        let model = provider == .anthropic ? name : "\(provider.displayName) · \(name)"
        guard contextTokens > 0 else { return model }
        return "\(model) · \(AgentFormat.tokens(contextTokens)) tokens"
    }
}

/// A finished request's outcome as the history shows it, read from the label saved in `thread.json`.
/// Titles, symbols and tones match the live `AgentOutcomeSummary`, so a request reads the same after a relaunch.
public struct AgentRequestOutcome: Equatable, Sendable {
    public let tone: AgentLogRow.Tone
    public let symbol: String
    public let title: String
    /// The saved detail (an API error body, a refusal category, the last build errors), shown as-is.
    public let detail: String?

    public init(label: String, detail: String?, caps: AgentRunner.Caps = .init()) {
        self.detail = detail
        guard let outcome = Self.outcome(label: label, detail: detail) else {
            (tone, symbol, title) = (.neutral, "circle.dashed", "Didn't Finish")
            return
        }
        let live = AgentOutcomeSummary(outcome, caps: caps)
        (tone, symbol, title) = (live.tone, live.symbol, live.title)
    }

    /// The inverse of the runner's labels. Details only feed the presentation, so diagnostics stay empty.
    private static func outcome(label: String, detail: String?) -> AgentRunner.Outcome? {
        switch label {
        case "succeeded": .succeeded(launched: false)
        case "failed_builds": .failedBuilds([])
        case "turn_limit": .turnLimit
        case "refused": .refused(category: detail)
        case "needs_key": .needsKey
        case "missing_key": .missingKey
        case "api_error": .apiError(detail ?? "")
        case "build_unavailable": .buildUnavailable(detail ?? "")
        case "cancelled": .cancelled
        case "ended_without_build": .endedWithoutBuild
        case "answered": .answered
        case "new_chat_needed": .newChatNeeded(detail: detail)
        case "context_full": .contextFull
        default: nil
        }
    }
}

/// One line of figures for a request ("3 turns · 2 builds · 1m 12s · $0.04") and the files it changed.
public struct AgentRequestDigest: Equatable, Sendable {
    public static let namedFiles = 2

    public let stats: String
    /// Up to `namedFiles` names, then "and N more"; nil when nothing changed.
    public let filesChanged: String?

    public init(log: [AgentLogEntry], wallTimeSeconds: Double, costUSD: Double?, filesChanged: [String]) {
        let turns = log.filter { if case .turnUsage = $0.kind { true } else { false } }.count
        let builds = log.filter { if case .build = $0.kind { true } else { false } }.count
        var parts = [AgentFormat.count(turns, "turn"), AgentFormat.count(builds, "build"),
                     AgentFormat.duration(wallTimeSeconds)]
        if costUSD != nil { parts.append(Pricing.format(costUSD)) }
        stats = parts.joined(separator: " · ")
        self.filesChanged = Self.describe(filesChanged)
    }

    public init(_ summary: AgentRequestSummary) {
        self.init(log: summary.log, wallTimeSeconds: summary.wallTimeSeconds, costUSD: summary.costUSD,
                  filesChanged: summary.filesChanged)
    }

    private static func describe(_ files: [String]) -> String? {
        guard !files.isEmpty else { return nil }
        let named = files.prefix(namedFiles).joined(separator: ", ")
        let rest = files.count - namedFiles
        return rest > 0 ? "\(named) and \(rest) more" : named
    }
}
