import Foundation
import Observation

/// Where the welcome flow's navigation stack goes, and the screens the "Add an API key" sheet pushes.
public enum WelcomeDestination: Hashable, Sendable {
    case sdk
    case agent
    case key(KeyScreenKind)
    case customServer
    case model
}

/// The first-run flow: Welcome, then the iOS SDK, then the optional AI agent. It runs once: a fresh install sees it,
/// an existing user (a project or a saved key) never does, and any way out of it (Later, Not now, Done, dismissing)
/// is remembered.
@MainActor @Observable
public final class WelcomeFlow {
    static let completedKey = "hasCompletedWelcome"

    /// The step 2 button: "Later" while nothing is happening, "Continue" once a download is under way or done
    /// (it keeps running in the background).
    public enum SDKStepAction: Equatable, Sendable {
        case later, `continue`

        public init(_ phase: SDKSetupModel.Phase) {
            switch phase {
            case .missing, .outdated, .failed: self = .later
            case .downloading, .importing, .installed: self = .continue
            }
        }

        public var title: String {
            switch self {
            case .later: "Later"
            case .continue: "Continue"
            }
        }
    }

    /// The step 3 button (and the "Add an API key" sheet's): "Not now" until a key is saved, then "Done".
    public enum AgentStepAction: Equatable, Sendable {
        case notNow, done

        public init(hasAgentKey: Bool) { self = hasAgentKey ? .done : .notNow }

        public var title: String {
            switch self {
            case .notNow: "Not now"
            case .done: "Done"
            }
        }
    }

    public private(set) var isPresented = false
    /// The screens pushed over Welcome.
    public var path: [WelcomeDestination] = []

    @ObservationIgnored private let storage: UserDefaults
    /// Runs when the person leaves the flow (not when an existing user is marked done): the app uses it so a new user
    /// never sees older What's New entries on their next update.
    @ObservationIgnored private let onFinish: @MainActor () -> Void

    public init(storage: UserDefaults, onFinish: @escaping @MainActor () -> Void = {}) {
        self.storage = storage
        self.onFinish = onFinish
    }

    private var hasCompleted: Bool { storage.bool(forKey: Self.completedKey) }

    /// Decides at launch, and presents the flow on a fresh install. An existing user is marked done, so removing
    /// every project or key later never brings the flow back. Returns whether it is showing.
    @discardableResult
    public func presentIfFirstRun(hasProjects: Bool, hasAgentKey: Bool) -> Bool {
        guard !hasCompleted else { return false }
        guard !hasProjects, !hasAgentKey else {
            markCompleted()
            return false
        }
        path = []
        isPresented = true
        return true
    }

    /// Step 1's Continue.
    public func continueFromWelcome() { path = [.sdk] }

    /// Step 2's Later or Continue: on to the agent. The flow counts as seen from here.
    public func leaveSDKStep() {
        markCompleted()
        onFinish()
        path.append(.agent)
    }

    /// Not now, Done, or the sheet going away by any other route.
    public func finish() {
        markCompleted()
        onFinish()
        isPresented = false
    }

    private func markCompleted() { storage.set(true, forKey: Self.completedKey) }
}

/// One provider row in the agent step, in Settings order. The descriptions say what each is, never which to pick.
public struct AgentProviderChoice: Equatable, Sendable, Identifiable {
    public let provider: ModelProvider
    public let title: String
    public let detail: String

    public var id: ModelProvider { provider }

    @MainActor public static let all: [AgentProviderChoice] = [.anthropic] + ProvidersSettingsModel.keyedProviders.map(builtIn) + [.custom]

    static let anthropic = AgentProviderChoice(provider: .anthropic, title: "Anthropic", detail: "Claude models.")
    static let custom = AgentProviderChoice(provider: .custom, title: "Custom server",
                                            detail: "A server you run, such as Ollama or LM Studio.")

    private static func builtIn(_ provider: ModelProvider) -> AgentProviderChoice {
        let detail = switch provider {
        case .openai: "GPT models."
        case .deepseek: "DeepSeek models."
        case .openrouter: "Models from many providers with one key."
        case .anthropic, .custom: ""
        }
        return AgentProviderChoice(provider: provider, title: provider.displayName, detail: detail)
    }
}

/// The agent step's text, shared by the welcome flow and the "Add an API key" sheet.
public enum AgentKeySetupCopy {
    public static let title = "AI agent"
    public static let addKeyTitle = "Add an API key"
    public static let message = "The agent uses your own API key from an AI provider. You pay the provider directly; "
        + "Appwright never sees your key."
    public static let footer = "You can still create, edit and run apps without the agent. Add a key any time in Settings."
    public static let modelFooter = "Your key is saved. Choose one of that provider's models for the agent to use."
}
