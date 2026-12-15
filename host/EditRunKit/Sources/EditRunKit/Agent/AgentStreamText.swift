import Foundation

/// The text streaming in for the current turn, for the live log. Thinking is flagged but never shown.
public struct AgentStreamText: Equatable, Sendable {
    /// Only the tail is kept; the view shows a few lines.
    public static let maxCharacters = 600

    public private(set) var text = ""
    public private(set) var isThinking = false
    /// The `write_file` or `edit_file` call being typed right now, for the live card. In memory only.
    public private(set) var liveWrite: ToolInputPreview?
    /// The live write's real line change against the file it replaces. Set by the session, which can read the file.
    public private(set) var liveChange: LiveWriteChange?
    private var turn = 0

    public init() {}

    public func applying(_ delta: AgentDelta, turn: Int) -> AgentStreamText {
        var next = turn == self.turn ? self : AgentStreamText(turn: turn)
        switch delta {
        case .text(let chunk):
            next.isThinking = false
            next.text = String((next.text + chunk).suffix(Self.maxCharacters))
        case .thinking:
            next.isThinking = true
        case .toolStart:
            next.isThinking = false
            next.liveWrite = nil
            next.liveChange = nil
        case .reset:
            next = AgentStreamText(turn: turn)
        case .toolInput(let preview):
            next.liveWrite = preview
        }
        return next
    }

    /// Ends the live write once its turn's streaming is over. The runner logs a turn's entries only after the turn
    /// returns (or pauses or is cancelled), so any new entry means the write either landed or never will, whether it
    /// ended in a file card, a tool error, or a network pause. A phase other than thinking says the same.
    public func settling(afterLog newEntries: ArraySlice<AgentLogEntry>, phase: AgentRunner.Phase) -> AgentStreamText {
        guard liveWrite != nil else { return self }
        if !newEntries.isEmpty { return clearingLiveWrite() }
        if case .thinking = phase { return self }
        return clearingLiveWrite()
    }

    /// What the live row may show for `phase`: the live write only while the model is typing, so a pause or a run
    /// status always wins.
    public func visible(in phase: AgentRunner.Phase) -> AgentStreamText {
        if case .thinking = phase { return self }
        return clearingLiveWrite()
    }

    private func clearingLiveWrite() -> AgentStreamText {
        var next = self
        next.liveWrite = nil
        next.liveChange = nil
        return next
    }

    public func withLiveChange(_ change: LiveWriteChange?) -> AgentStreamText {
        guard liveWrite != nil else { return self }
        var next = self
        next.liveChange = change
        return next
    }

    private init(turn: Int) { self.turn = turn }
}
