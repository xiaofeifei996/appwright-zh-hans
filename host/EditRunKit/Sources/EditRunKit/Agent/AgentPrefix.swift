import Foundation

/// The part of every request that thinking-block signatures are bound to: the system prompt and the tool
/// definitions. A thread stores the pair it started with and replays it, so a relaunch or an app update can't
/// change the prefix under the signed thinking blocks already in the thread.
public struct AgentPrefix: Equatable, Sendable {
    public let system: String
    public let tools: [ToolSpec]

    public init(system: String, tools: [ToolSpec]) { self.system = system; self.tools = tools }

    /// What this build offers a new thread when no Brave key is set.
    public static var current: AgentPrefix { current(webSearch: false) }

    /// What this build offers a new thread. Without the iOS SDK, `build` and `run` are left out and the prompt says why.
    /// `web_search` and its prompt lines are in only when `webSearch` is true, which
    /// the caller decides from whether a Brave key exists at the moment the chat starts.
    public static func current(webSearch: Bool, buildAvailable: Bool = true,
                               build: AgentPrompt.BuildContext = .unspecified) -> AgentPrefix {
        AgentPrefix(system: AgentPrompt.system(webSearch: webSearch, build: build) + (buildAvailable ? "" : AgentPrompt.buildUnavailableNote),
                    tools: AgentTools.specs(webSearch: webSearch, buildAvailable: buildAvailable))
    }
}
