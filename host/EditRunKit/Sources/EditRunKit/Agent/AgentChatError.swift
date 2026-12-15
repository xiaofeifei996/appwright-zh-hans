import Foundation

public enum AgentChatError: Error, Equatable, Sendable {
    /// A request is running; sending, undoing and starting a new chat wait for it.
    case busy
    /// The snapshot counter can't advance; the thread is unusable, so start a New chat.
    case snapshotCounterExhausted
    /// The agent is waiting for answers to its questions; answer them (or cancel) first.
    case awaitingAnswer
    /// `answer` was called with no question pending.
    case noPendingQuestion
    /// The answers don't fit the pending questions (a bug in the answering UI); the question stays pending.
    case invalidAnswers(String)
    /// The agent is waiting for the app to come to the foreground; resume it (or cancel) first.
    case paused
    /// `resumePaused` was called with nothing paused.
    case noPausedRequest
    /// `continueInterrupted` was called with no interrupted request.
    case noInterruptedRequest
    /// `retryFailed` was called with no failed request to resume (none, or a newer message moved the chat on).
    case noFailedRequest
    /// `review` was called for a request that can't be reviewed: unknown, changed nothing, or its files are gone.
    case reviewUnavailable
    /// `pickModel` was called after the chat's first request: its model is fixed from then on.
    case modelLocked
}

/// Why a request is being cancelled.
public enum AgentCancelReason: Equatable, Sendable {
    case user
    /// The system ended the background task the request was running under. It is cancelled exactly like the user's
    /// Cancel, and its log says so.
    case backgroundExpired
}

extension AgentThreadError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .corrupt, .invalidStructure: "This chat's history couldn't be read. Start a new chat; your project files aren't affected."
        case .unsupportedSchema: "This chat was saved by a newer version of the app. Start a new chat; your project files aren't affected."
        }
    }

    /// The technical reason, for logs and a "Copy Details" button. Never shown as the message.
    public var diagnosticDetail: String {
        switch self {
        case .corrupt(let detail): "Saved chat damaged: \(detail)"
        case .invalidStructure(let detail): "Saved chat out of order: \(detail)"
        case .unsupportedSchema(let version): "Saved chat format \(version) is newer than this app supports"
        }
    }
}

extension AgentChatError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .busy: "The agent is already working on a request."
        case .snapshotCounterExhausted: "This chat's undo history can't advance."
        case .awaitingAnswer: "The agent is waiting for your answers. Answer its questions or cancel first."
        case .noPendingQuestion: "There is no question waiting for an answer."
        case .invalidAnswers(let detail): "Those answers don't fit the questions (\(detail))."
        case .paused: "The agent is waiting for you to come back to test the app. Resume it or cancel first."
        case .noPausedRequest: "There is no paused request to resume."
        case .noInterruptedRequest: "There is no interrupted request to continue."
        case .noFailedRequest: "There is no failed request to retry."
        case .modelLocked: "This chat's model is fixed once its first message is sent. Start a new chat to use another."
        case .reviewUnavailable: "That request can't be reviewed: its files from before and after are no longer saved."
        }
    }
}

extension AgentChatArchiveError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .noActiveThread: "There is no chat to keep."
        case .alreadyArchived: "This chat is already in your chat list."
        case .unknownChat: "That chat is no longer in the list."
        case .activeSlotOccupied: "Finish or start a new chat before reopening another."
        }
    }
}

extension AgentSnapshotError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .nothingToUndo: "There are no agent changes left to undo."
        case .corrupt(let detail): "The saved copy of the files is damaged (\(detail))."
        case .notFound: "That checkpoint is no longer there."
        case .notDeletable: "Only checkpoints you saved yourself can be deleted."
        case .undoCrossesImport: "An import replaced the project after this change. Restore “Before import” instead."
        }
    }
}
