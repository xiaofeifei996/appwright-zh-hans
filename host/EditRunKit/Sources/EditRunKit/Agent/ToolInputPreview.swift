import Foundation

/// A tool call whose input is still streaming: what the live card shows. Never persisted.
public struct ToolInputPreview: Equatable, Sendable {
    /// Tools whose partial input is surfaced. For `edit_file` only the name is read: its edits aren't the file.
    public static let streamedTools: Set<String> = ["write_file", AgentTools.editFileName]

    /// The content block's index in the turn, which tells one call from another.
    public let index: Int
    public let tool: String
    /// The file's name once the model has finished typing it; nil before.
    public let name: String?
    /// The newest lines typed so far (at most four, each clipped).
    public let tailLines: [String]
    /// Every line typed so far, including the one being typed.
    public let lineCount: Int
    /// The call's input is complete.
    public let isFinal: Bool
    /// Everything typed so far, so the live card can count real changes against the old file. Never persisted.
    public let contents: String

    public init(index: Int, tool: String, name: String?, tailLines: [String], lineCount: Int, isFinal: Bool,
                contents: String = "") {
        self.index = index; self.tool = tool; self.name = name; self.tailLines = tailLines
        self.lineCount = lineCount; self.isFinal = isFinal; self.contents = contents
    }

    /// "Writing" or "Editing", for the live card's title.
    public var verb: String { tool == AgentTools.editFileName ? "Editing" : "Writing" }

    /// "Editing Foo.swift", or "Editing…" before the name has arrived.
    public var title: String { name.map { "\(verb) \($0)" } ?? "\(verb)…" }

    /// Whether the typed text is the file's new contents, so the card can count its lines against the old file.
    /// An edit's text is only a piece of the file.
    public var countsLines: Bool { tool != AgentTools.editFileName }

    /// Nothing worth drawing yet: no name and no text.
    var isEmpty: Bool { name == nil && lineCount == 0 }
}

/// Lets one preview through per `interval` for each content block (the first at once), and every final one. This
/// keeps the main actor to about ten small updates a second however fast the model types.
public struct ToolInputThrottle {
    public let interval: TimeInterval
    private let now: () -> Date
    private var lastEmit: [Int: Date] = [:]

    public init(interval: TimeInterval = 0.1, now: @escaping () -> Date = Date.init) {
        self.interval = interval; self.now = now
    }

    public mutating func offer(_ preview: ToolInputPreview) -> ToolInputPreview? {
        let current = now()
        if !preview.isFinal, let last = lastEmit[preview.index], current.timeIntervalSince(last) < interval { return nil }
        lastEmit[preview.index] = current
        return preview
    }
}
