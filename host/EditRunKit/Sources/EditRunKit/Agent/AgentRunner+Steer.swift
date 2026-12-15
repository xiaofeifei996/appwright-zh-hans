import Foundation

/// A message the user added while the agent was working, waiting for the next tool-result boundary.
public struct QueuedNote: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public init(id: UUID = UUID(), text: String) { self.id = id; self.text = text }
}

/// Steering a run in flight: the user's added messages wait in `queued` and join the next user message, after its
/// tool results. The runner never sends them as a request of their own: when the run ends first they stay queued
/// for the chat to send (or hand back).
extension AgentRunner {
    static let steerFrame = "The user added this while you were working:"

    /// Queues `text` for the next tool-result boundary. Nil (nothing queued) for blank text, before the run starts,
    /// once it has finished, and while it waits on the user's answers, which are a separate channel.
    @discardableResult
    public func enqueue(_ text: String) -> UUID? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch phase {
        case .idle, .asking, .finished: return nil
        case .thinking, .tool, .building, .runningApp, .paused: break
        }
        let note = QueuedNote(text: trimmed)
        queued.append(note)
        return note.id
    }

    /// Takes a message back before it is delivered; a delivered or unknown one is left alone.
    public func withdraw(_ id: UUID) { queued.removeAll { $0.id == id } }

    /// Empties the queue and returns what it held, in send order.
    @discardableResult
    public func takeQueued() -> [QueuedNote] {
        defer { queued = [] }
        return queued
    }

    /// The text a delivered batch reaches the model as: the frame, then the messages in send order.
    static func steerText(joining notes: [QueuedNote]) -> String {
        ([steerFrame] + notes.map(\.text)).joined(separator: "\n\n")
    }

    /// Called at the tool-result boundary: moves the queue into the round's user message and the log.
    func deliverQueued() {
        let notes = takeQueued()
        guard !notes.isEmpty else { return }
        pendingResults.append(.text(Self.steerText(joining: notes)))
        append(.userAdded(text: notes.map(\.text).joined(separator: "\n\n")))
    }
}
