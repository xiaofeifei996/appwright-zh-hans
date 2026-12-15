import Foundation

/// Where a run's files go: `Documents/runs/<folderName>/{agent.json,progress.jsonl}`.
public enum AgentRunFiles {
    public static let recordName = "agent.json"
    public static let progressName = "progress.jsonl"

    /// `<ISO-8601 stamp without colons>-agent-<module>`, matching the build runs' naming. A chat passes `unique`
    /// (a short random string) so two requests in the same second never share a folder.
    public static func folderName(startedAt: Date, projectName: String, unique: String? = nil) -> String {
        let stamp = ISO8601DateFormatter().string(from: startedAt).replacingOccurrences(of: ":", with: "")
        let base = "\(stamp)-agent-\(ModuleName.derive(projectName: projectName, reserved: []))"
        return unique.map { "\(base)-\($0)" } ?? base
    }
}

/// One `progress.jsonl` line, appended after each turn so a crash still leaves a record of the run.
public struct AgentProgressLine: Codable, Equatable, Sendable {
    public let turn: Int
    public let phase: String
    /// Totals so far.
    public let usage: TokenUsage
    public let costUSD: Double?
    public let builds: Int
    public let failedBuilds: Int
    public let wallTimeSeconds: Double
    /// What happened since the previous line.
    public let events: [String]

    public init(turn: Int, phase: String, usage: TokenUsage, costUSD: Double?, builds: Int, failedBuilds: Int,
                wallTimeSeconds: Double, events: [String]) {
        self.turn = turn; self.phase = phase; self.usage = usage; self.costUSD = costUSD; self.builds = builds
        self.failedBuilds = failedBuilds; self.wallTimeSeconds = wallTimeSeconds; self.events = events
    }

    /// Compact JSON (newlines inside strings are escaped) followed by one newline.
    public func jsonLine() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self) + Data("\n".utf8)
    }

    public static func event(_ kind: AgentLogEntry.Kind) -> String {
        switch kind {
        case .toolCall(let name, let target): ["call", name, target].compactMap { $0 }.joined(separator: " ")
        case .fileWritten(let name, let bytes, _, _): "wrote \(name) (\(AgentFormat.count(bytes, "byte")))"
        case .fileDeleted(let name): "deleted \(name)"
        case .build(true, _, _): "build succeeded"
        case .build(false, let errors, _): "build failed (\(AgentFormat.count(errors, "error")))"
        case .toolError(let name, let message): "\(name) error: \(message)"
        case .userAdded(let text): "user added: “\(text.count > 60 ? String(text.prefix(60)) + "…" : text)”"
        case .askedQuestions(let count): "asked \(AgentFormat.count(count, "question"))"
        case .stoppedInBackground: "stopped in background"
        case .ranApp(let outcome, let ranForMs, let final, _, _, _, _, _, _, _): "\(final ? "final check" : "ran app"): \(outcome.rawValue) (\(ranForMs) ms)"
        case .readDesignGuide(let topic): "read design guide \(topic)"
        case .lookedUpDocs(let path, let label): "looked up docs \(path) (\(label))"
        case .assetWritten(let name, let bytes, _, _): "wrote asset \(name) (\(AgentFormat.count(bytes, "byte")))"
        case .assetDownloaded(let name, let bytes, let host): "downloaded \(name) (\(AgentFormat.count(bytes, "byte"))) from \(host)"
        case .assetDeleted(let name): "deleted asset \(name)"
        case .namedApp(let name): "named the app \(name)"
        case .renamedApp(let name): "renamed the app to \(name)"
        case .updatedNotes: "updated project notes"
        case .askedNetworkAccess(let domain): "asked to use \(domain)"
        case .networkAccess(let domain, let approved): "\(approved ? "allowed" : "denied") network access to \(domain)"
        case .readPage(let url, _, _, let slice, let bytes): "read page \(url) (\(slice.label), \(AgentFormat.count(bytes, "byte")))"
        case .searchedWeb(let query, let results): "searched the web for “\(query)” (\(AgentFormat.count(results, "result")))"
        case .viewedAttachment(let name): "viewed attachment \(name)"
        case .addedToApp(let attachment, let asset, let bytes):
            "added \(attachment) to the app" + (asset == attachment ? "" : " as \(asset)") + " (\(AgentFormat.count(bytes, "byte")))"
        case .addedPackage(let name, let tag, let license): "added package \(name) \(tag)" + (license.map { " (\($0))" } ?? "")
        case .removedPackage(let name): "removed package \(name)"
        case .compiledPackage(let name, let index, let total, let ms): "compiled \(name) (\(index) of \(total)) in \(ms) ms"
        case .pausedForNetwork(let detail): "paused for network: \(detail)"
        case .thinkingDropped(let detail): "thinking dropped" + (detail.isEmpty ? "" : " (\(detail))")
        case .turnUsage(let turn, let usage, let cost): "turn \(turn): \(AgentFormat.usage(usage)) · \(Pricing.format(cost))"
        }
    }
}
