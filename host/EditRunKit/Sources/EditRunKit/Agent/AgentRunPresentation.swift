import Foundation

/// The run screen's header figures: turn and failed-build counts against their caps, tokens and cost.
public struct AgentRunHeader: Equatable, Sendable {
    public let turns: String
    public let failedBuilds: String
    public let tokensIn: String
    public let tokensOut: String
    /// Cache reads plus cache writes.
    public let tokensCached: String
    public let cost: String

    public init(turns: Int, failedBuilds: Int, caps: AgentRunner.Caps, usage: TokenUsage, costUSD: Double?) {
        self.turns = "\(turns)/\(caps.maxTurns)"
        self.failedBuilds = "\(failedBuilds)/\(caps.maxFailedBuilds)"
        tokensIn = AgentFormat.tokens(usage.input)
        tokensOut = AgentFormat.tokens(usage.output)
        tokensCached = AgentFormat.tokens(usage.cacheRead + usage.cacheWrite)
        cost = Pricing.format(costUSD)
    }

    /// What the agent is doing right now, or nil once the run is over.
    public static func status(_ phase: AgentRunner.Phase) -> String? {
        switch phase {
        case .idle: "Starting"
        case .thinking: "Thinking"
        case .tool(let name):
            switch name {
            case "write_file": "Writing files"
            case AgentTools.editFileName: "Editing files"
            case "read_file", "list_files": "Reading files"
            case "delete_file": "Deleting a file"
            case AgentTools.grepFilesName: "Searching files"
            default: AgentLogPresentation.label(of: name)
            }
        case .building: "Building"
        case .runningApp: "Running the app"
        case .paused: "Waiting for you to come back"
        case .asking: "Waiting for your answers"
        case .finished: nil
        }
    }
}

/// How a finished run is presented: what happened, what to show, and what the user can do next.
public struct AgentOutcomeSummary: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// The saved key needs checking or replacing.
        case openSettings
        /// There is no key yet: the "Add an API key" sheet.
        case addKey
    }

    public let tone: AgentLogRow.Tone
    public let symbol: String
    public let title: String
    public let message: String
    /// Text shown as-is (an API error body, a refusal category, a build problem).
    public let detail: String?
    /// Errors first, then warnings.
    public let diagnostics: [Diagnostic]
    public let action: Action?
    /// The final build should be launched in the embedded runtime.
    public let launches: Bool
    /// The chat can't go on, so the card offers New Chat.
    public let offersNewChat: Bool

    public init(_ outcome: AgentRunner.Outcome, caps: AgentRunner.Caps) {
        var tone = AgentLogRow.Tone.warning
        var detail: String?
        var diagnostics: [Diagnostic] = []
        var action: Action?
        var launches = false
        var offersNewChat = false
        let symbol: String, title: String, message: String
        switch outcome {
        case .succeeded(let launched):
            (tone, symbol, title, launches) = (.success, "checkmark.seal.fill", "App Built", launched)
            message = "It compiled on this iPhone. Launching it now."
        case .failedBuilds(let found):
            (tone, symbol, title) = (.failure, "xmark.octagon.fill", "Still Not Compiling")
            message = "The project failed to build \(caps.maxFailedBuilds) times, so the agent stopped. These are the last errors."
            diagnostics = found.filter { $0.severity == .error } + found.filter { $0.severity != .error }
        case .turnLimit:
            (symbol, title) = ("clock.badge.exclamationmark", "Turn Limit Reached")
            message = "The agent used all \(caps.maxTurns) turns without finishing a successful build."
        case .refused(let category):
            (symbol, title, detail) = ("hand.raised.fill", "Request Declined", category)
            message = "The agent declined to build this app."
        case .needsKey:
            (symbol, title, action) = ("key.fill", "API Key Needed", .openSettings)
            message = "The provider didn't accept the saved key. Check it in Agent Settings, then try again."
        case .missingKey:
            (symbol, title, action) = ("key.fill", "API Key Needed", .addKey)
            message = "Add an API key to use the agent."
        case .apiError(let text):
            (tone, symbol, title, detail) = (.failure, "exclamationmark.triangle.fill", "API Error", text)
            message = "The request to the provider failed."
        case .buildUnavailable(let reason):
            (symbol, title, detail) = ("hammer", "Couldn't Build", reason)
            message = "The compiler couldn't run, so the agent stopped."
        case .cancelled:
            (tone, symbol, title) = (.neutral, "stop.circle", "Cancelled")
            message = "The run was stopped. Files written so far are in the project."
        case .endedWithoutBuild:
            (symbol, title) = ("questionmark.circle", "Stopped Without a Build")
            message = "The agent finished without building its latest changes."
        case .answered:
            (tone, symbol, title) = (.neutral, "text.bubble", "Answer")
            message = "No files were changed."
        case .newChatNeeded:
            (tone, symbol, title, offersNewChat) = (.failure, "arrow.triangle.2.circlepath", "Start a New Chat", true)
            message = "The provider rejected part of this conversation, so it can't be continued. Start a new chat to keep going."
        case .contextFull:
            (tone, symbol, title, offersNewChat) = (.failure, "text.badge.xmark", "Chat Too Long", true)
            message = AgentRunner.contextFullMessage
        }
        self.offersNewChat = offersNewChat
        self.tone = tone; self.symbol = symbol; self.title = title; self.message = message
        self.detail = detail; self.diagnostics = diagnostics; self.action = action; self.launches = launches
    }
}
