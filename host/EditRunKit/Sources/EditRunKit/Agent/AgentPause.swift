import Foundation

/// Why a request is held back from running the app.
public enum AgentPauseReason: String, Codable, Equatable, Sendable {
    /// The agent called `run`.
    case run
    /// The runner's own check before it declares success.
    case finalCheck
    /// The model call failed on a connection error while the app was away: the request waits to be back before it
    /// calls again. Never saved: a relaunch finds the thread ending in the user's message and `send` continues it.
    case network
}

/// Held by the host until the app can be shown: in the foreground, with the project's agent sheet visible. The runner
/// awaits it just before the run handler, for both `run` and the final check. It must throw `CancellationError` when its
/// task is cancelled, or a cancelled request would wait for the user forever. Nil gates (evals, one-shot runs) never wait.
public protocol AgentForegroundGate: Sendable {
    @MainActor func waitUntilReady(for reason: AgentPauseReason) async throws
    /// Whether the app left the foreground at any point since `since` (or is away now). A connection error from a call
    /// that spanned such a stretch was most likely the suspension, so the request pauses rather than fails.
    @MainActor func wasAway(since: Date) -> Bool
}

extension AgentForegroundGate {
    @MainActor public func wasAway(since: Date) -> Bool { false }
}

/// A tool result gathered before a pause, kept so a reload can answer the same tool calls again.
public struct AgentPartialResult: Codable, Equatable, Sendable {
    public var toolUseID: String
    public var text: String
    public var isError: Bool
    /// The image a `view_attachment` result carries; nil for every other result (and in older files).
    public var attachment: AttachmentRef?
    /// The screenshots a `run` result carries; empty for every other result (and in older files).
    public var screenshots: [ScreenshotRef]
    public init(toolUseID: String, text: String, isError: Bool, attachment: AttachmentRef? = nil,
                screenshots: [ScreenshotRef] = []) {
        self.toolUseID = toolUseID; self.text = text; self.isError = isError; self.attachment = attachment
        self.screenshots = screenshots
    }

    /// `screenshot` is how files before P-11 kept a run result's single image.
    private enum CodingKeys: String, CodingKey { case toolUseID, text, isError, attachment, screenshot, screenshots }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        toolUseID = try c.decode(String.self, forKey: .toolUseID)
        text = try c.decode(String.self, forKey: .text)
        isError = try c.decode(Bool.self, forKey: .isError)
        attachment = try c.decodeIfPresent(AttachmentRef.self, forKey: .attachment)
        screenshots = try c.decodeIfPresent([ScreenshotRef].self, forKey: .screenshots)
            ?? (try c.decodeIfPresent(ScreenshotRef.self, forKey: .screenshot)).map { [$0] } ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(toolUseID, forKey: .toolUseID)
        try c.encode(text, forKey: .text)
        try c.encode(isError, forKey: .isError)
        try c.encodeIfPresent(attachment, forKey: .attachment)
        if !screenshots.isEmpty { try c.encode(screenshots, forKey: .screenshots) }
    }
}

/// What a saved, unfinished request is waiting for.
public enum AgentPause: Equatable, Sendable {
    /// The user's answers to the thread's trailing `ask_user` call.
    case answer
    /// The foreground, for the trailing assistant message's `run` call. `partialResults` answer the calls before it.
    case run(toolUseID: String, partialResults: [AgentPartialResult])
    /// The foreground, for the final check after the assistant's closing message.
    case finalCheck
}

extension AgentPause: Codable {
    private enum Kind: String, Codable { case answer, run, finalCheck }
    private enum CodingKeys: String, CodingKey { case kind, toolUseID, partialResults }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .answer: self = .answer
        case .finalCheck: self = .finalCheck
        case .run:
            self = .run(toolUseID: try c.decode(String.self, forKey: .toolUseID),
                        partialResults: try c.decodeIfPresent([AgentPartialResult].self, forKey: .partialResults) ?? [])
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .answer: try c.encode(Kind.answer, forKey: .kind)
        case .finalCheck: try c.encode(Kind.finalCheck, forKey: .kind)
        case .run(let id, let partial):
            try c.encode(Kind.run, forKey: .kind)
            try c.encode(id, forKey: .toolUseID)
            try c.encode(partial, forKey: .partialResults)
        }
    }
}
