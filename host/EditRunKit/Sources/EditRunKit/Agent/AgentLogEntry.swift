import Foundation

public struct AgentLogEntry: Identifiable, Equatable, Sendable, Codable {
    public enum Kind: Equatable, Sendable, Codable {
        /// `target` is the file a read, write or delete names.
        case toolCall(name: String, target: String? = nil)
        /// The line counts are nil in threads saved before they were recorded.
        case fileWritten(name: String, bytes: Int, linesAdded: Int? = nil, linesRemoved: Int? = nil)
        case fileDeleted(name: String)
        /// `errors` holds the first few errors of a failed build; nil in threads saved before they were recorded.
        case build(succeeded: Bool, errorCount: Int, errors: [AgentBuildError]? = nil)
        case toolError(name: String, message: String)
        case turnUsage(turn: Int, usage: TokenUsage, costUSD: Double?)
        case askedQuestions(count: Int)
        /// The app was launched and watched, by the agent's `run` or by the runner's final check.
        /// `screenshot` is set when an image of the app's screen went to the model; `shot` whenever a frame was captured
        /// (a blank one has no `screenshot`). Both are nil in threads saved before screenshots existed.
        /// P-11: `steps` is how each of the run's steps went; `extraScreenshots` and `extraShots` are the images and
        /// frames after the first; `hangMs` is the longest main-thread hang and `peakBytes` the memory peak over launch.
        /// All are nil in threads saved before steps existed, and for a run that had none.
        case ranApp(outcome: AgentAppRunOutcome, ranForMs: Int, final: Bool, screenshot: ScreenshotRef? = nil,
                    shot: ScreenshotRecord? = nil, steps: [AgentStepLine]? = nil, extraScreenshots: [ScreenshotRef]? = nil,
                    hangMs: Int? = nil, peakBytes: Int? = nil, extraShots: [ScreenshotRecord]? = nil)
        /// The system ended the request's background task, which is treated exactly like the user's Cancel.
        case stoppedInBackground
        /// The agent read one topic of the design guide (`topic` is its slug).
        case readDesignGuide(topic: String)
        /// The agent looked up an Apple docs page; `label` is the fetched page's short title, e.g. "SwiftUI › Button".
        case lookedUpDocs(path: String, label: String)
        /// The agent wrote or replaced a non-Swift project file.
        /// The line counts are set for text assets only.
        case assetWritten(name: String, bytes: Int, linesAdded: Int? = nil, linesRemoved: Int? = nil)
        /// A download finished and was kept; `host` is the server that sent the bytes.
        case assetDownloaded(name: String, bytes: Int, host: String)
        case assetDeleted(name: String)
        /// The agent gave the app its home-screen name (the user hadn't renamed it).
        case namedApp(name: String)
        /// The agent renamed the app because the user asked.
        case renamedApp(name: String)
        /// The agent replaced the project's notes.
        case updatedNotes
        /// The API couldn't verify some thinking blocks against the conversation prefix, so the request was retried
        /// with those blocks dropped. `detail` is what the API reported about it.
        case thinkingDropped(detail: String)
        /// A connection error cut the model call while the app was away; the request waited for the user's return.
        case pausedForNetwork(detail: String)
        /// The agent asked the user to approve a network domain (canonical `host[:port]`) and is waiting.
        case askedNetworkAccess(domain: String)
        /// How a network request was settled: the user's answer, or an approval the project already had.
        case networkAccess(domain: String, approved: Bool)
        /// The agent read a web page, or one slice of it. `bytes` is the text that reached the model.
        case readPage(url: String, title: String, host: String, slice: PageSlice, bytes: Int)
        /// The agent searched the web and got `results` hits.
        case searchedWeb(query: String, results: Int)
        /// The agent looked at one of the user's attachments again.
        case viewedAttachment(name: String)
        /// The agent copied an attachment into the app's assets as `asset`.
        case addedToApp(attachment: String, asset: String, bytes: Int)
        /// A Swift package was added to the project (`license` is nil when its LICENSE file was missing or unreadable).
        case addedPackage(name: String, tag: String, license: String?)
        case removedPackage(name: String)
        /// A build compiled one package module ("Compiling <name> (index of total)"); cached modules aren't logged.
        case compiledPackage(name: String, index: Int, total: Int, milliseconds: Int)
        /// The user added this to the request while the agent was working; it reached the model with the tool
        /// results of the round before this entry.
        case userAdded(text: String)
    }
    public let id: Int
    public let kind: Kind
    public init(id: Int, kind: Kind) { self.id = id; self.kind = kind }
}
