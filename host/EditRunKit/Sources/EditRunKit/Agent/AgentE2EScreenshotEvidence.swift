import Foundation

/// What the `-agent-e2e` run's `run(screenshot: true)` left behind: the `tool_result` the backend was sent, and the
/// screenshot records `agent.json` kept. A green run needs one image block and the `Screen (` summary in the result.
public struct AgentE2EScreenshotEvidence: Codable, Equatable, Sendable {
    public static let screenPrefix = "Screen ("

    /// Image blocks in the screenshot call's `tool_result`, as the backend received it.
    public let imageBlocks: Int
    /// A text block of that result starts with `Screen (`.
    public let hasScreenText: Bool
    /// `agent.json`'s `screenshots`; nil when the key is absent.
    public let records: [ScreenshotRecord]?

    public init(imageBlocks: Int, hasScreenText: Bool, records: [ScreenshotRecord]?) {
        self.imageBlocks = imageBlocks; self.hasScreenText = hasScreenText; self.records = records
    }

    /// Reads the `tool_result` for `toolUseID` out of what the backend was sent: the first request that carries it.
    public static func inspect(requests: [[AgentMessage]], toolUseID: String, records: [ScreenshotRecord]?) -> AgentE2EScreenshotEvidence {
        for messages in requests {
            for case .opaque(let json) in messages.flatMap(\.content) where json["tool_use_id"]?.stringValue == toolUseID {
                guard case .array(let parts)? = json["content"] else { continue }
                return AgentE2EScreenshotEvidence(
                    imageBlocks: parts.filter { $0["type"]?.stringValue == "image" }.count,
                    hasScreenText: parts.contains { $0["type"]?.stringValue == "text" && $0["text"]?.stringValue?.hasPrefix(screenPrefix) == true },
                    records: records)
            }
        }
        return AgentE2EScreenshotEvidence(imageBlocks: 0, hasScreenText: false, records: records)
    }

    public var reasons: [String] {
        var reasons: [String] = []
        if imageBlocks != 1 { reasons.append("the screenshot tool_result carried \(imageBlocks) image blocks, expected 1") }
        if !hasScreenText { reasons.append("the screenshot tool_result has no text block starting with \"\(Self.screenPrefix)\"") }
        if records?.count != 1 || records?.first?.blank != false {
            reasons.append("agent.json screenshots was \(records.map { "\($0.count) records" } ?? "absent"), expected one non-blank record")
        }
        return reasons
    }
}
