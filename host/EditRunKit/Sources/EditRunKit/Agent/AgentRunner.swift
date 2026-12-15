import Foundation
import Observation

/// The agent's own web access, apart from the guest app's network. `search` is nil until the user adds a Brave key.
public struct AgentWeb: Sendable {
    public let reader: any WebPageReading
    public let search: (any WebSearching)?
    public init(reader: any WebPageReading, search: (any WebSearching)?) { self.reader = reader; self.search = search }
}

/// Asks the user a batch of questions and returns their answers. It must throw `CancellationError` when its task is
/// cancelled, or a cancelled run would wait for the user forever.
public typealias AgentQuestionHandler = @MainActor (AgentQuestionBatch) async throws -> [AgentAnswer]

/// Drives one agent run: model turn, tools, build, fix, until a terminal `Outcome`.
/// All state is mutated on the main actor, so views can observe it directly.
@MainActor @Observable
public final class AgentRunner {

    /// What the host should do with the app once a request has succeeded.
    public enum EndLaunch: Equatable, Sendable {
        /// Nothing: the app crashed, was stopped, or was already dismissed.
        case none
        /// Launch the built app once, as before running existed.
        case needed
        /// The final check left the app running with its cover open; launching again would be a second launch.
        case leftOpen
    }

    public enum Outcome: Equatable, Sendable {
        case succeeded(launched: Bool)
        case failedBuilds([Diagnostic])
        case turnLimit
        case refused(category: String?)
        /// The provider rejected the saved key.
        case needsKey
        /// No key is saved for the model's provider.
        case missingKey
        case apiError(String)
        case buildUnavailable(String)
        case cancelled
        case endedWithoutBuild
        /// The agent changed nothing in the project and ended its turn with text: a question answered, not an app built.
        case answered
        /// The API rejected a thinking block's signature in an existing thread (e.g. a turn was served by a fallback
        /// model), so the conversation can't be continued.
        case newChatNeeded(detail: String?)
        /// The conversation reached the model's context window even after the guard's trim (or the API said the
        /// prompt is too long), so it can't be continued. The project is unchanged.
        case contextFull
    }

    public enum Phase: Equatable, Sendable {
        case idle
        case thinking(turn: Int)
        case tool(name: String)
        case building
        /// The app is open and being watched for the agent's `run` or the final check.
        case runningApp
        /// Held back from running the app until the foreground gate opens; the checkpoint taken at this point is
        /// resumable (see `pausePoint`).
        case paused(AgentPauseReason)
        /// Waiting for the user to answer the batch; the thread ends with its `ask_user` tool call.
        case asking(AgentQuestionBatch)
        case finished(Outcome)
    }

    static let notRun = "Not run: the request stopped."
    static let cutOffCall = "Your output was cut off before this call finished. Make smaller edits (edit_file) and try again."
    static let askUnavailable = "The user isn't available; decide yourself and mention your choices in the summary."
    static let askNotAlone = "ask_user must be the only tool call in its turn; the other calls ran. Ask again on its own."
    static func askRoundsExhausted(_ rounds: Int) -> String {
        "You've asked \(rounds) rounds of questions in this request. Decide the rest yourself and say what you chose in your summary."
    }
    static func networkRequestsExhausted(_ cap: Int) -> String {
        "You've asked for network access \(cap) times in this request. Build without more domains and say so in your summary."
    }
    static let referenceUnavailable = "Design guidance isn't available here."
    static func docsCapReached(_ cap: Int) -> String {
        "You've looked up Apple docs \(cap) times in this request. Decide from what you know."
    }
    static let webUnavailable = "Web access isn't available here."
    static func pageReadCapReached(_ cap: Int) -> String {
        "You've read \(cap) pages in this request. Work from what you've read."
    }
    static func searchCapReached(_ cap: Int) -> String {
        "You've searched the web \(cap) times in this request. Work from the results you have."
    }
    static func attachmentViewCapReached(_ cap: Int) -> String {
        "You've looked at attachments \(cap) times in this request. Work from what you've seen."
    }
    static func addToAppCapReached(_ cap: Int) -> String {
        "You've added \(cap) attachments to the app in this request. Use the files you have."
    }
    static func packageCapReached(_ cap: Int) -> String {
        "You've used all \(cap) add_package calls for this request. Work with the packages you have, or finish without more."
    }
    static let downloadsUnavailable = "Downloads aren't available here."
    static func downloadCapReached(_ cap: Int) -> String {
        "You've used \(cap) downloads in this request. Use the files you have, or draw the graphic in SwiftUI."
    }
    public static let finalCheckSeconds = 5
    static let nudge = "You haven't built the current files successfully yet. Call build() on the current files."

    public internal(set) var phase: Phase = .idle
    public internal(set) var log: [AgentLogEntry] = []
    /// The first changed lines of each write this process made, by log entry ID, for the expandable mini diff.
    /// In memory only: a reopened thread shows counts without a diff.
    public internal(set) var hunks: [Int: [DiffLine]] = [:]
    public internal(set) var usage = TokenUsage()
    public internal(set) var turns = 0
    public internal(set) var builds = 0
    public internal(set) var failedBuilds = 0
    public internal(set) var askRounds = 0
    public internal(set) var runs = 0
    public internal(set) var designGuideReads = 0
    public internal(set) var docsLookups = 0
    public internal(set) var downloadCalls = 0
    public internal(set) var pageReads = 0
    public internal(set) var webSearches = 0
    public internal(set) var attachmentViews = 0
    public internal(set) var addedToApp = 0
    public internal(set) var screenshots = 0
    public internal(set) var packageAdds = 0
    /// The project's packages as of the last add or remove in this request, for the run record.
    var packageRecords: [PackageRecord] = []
    /// What the host does with the app after a successful request; `.none` for any other outcome.
    public internal(set) var endLaunch: EndLaunch = .none
    /// What a reload must resume from while the phase is `.paused` or `.runningApp`; nil otherwise.
    public internal(set) var pausePoint: AgentPause?
    public internal(set) var questionRounds: [QuestionRound] = []
    /// Messages the user added while the run was working, not yet delivered (see `enqueue`). Delivered at the next
    /// tool-result boundary; left in place when the run ends first, for the chat to send or hand back.
    public internal(set) var queued: [QueuedNote] = []
    public internal(set) var servedModels: [String] = []
    public let caps: Caps

    /// Estimated cost so far, or nil once any turn was served by a model missing from the price table.
    public var costUSD: Double? { hasUnpricedTurn ? nil : knownCostUSD }
    /// The cost so far as the chat's running total adds it.
    public var liveCost: ChatCostTotal.Live { .init(knownUSD: knownCostUSD, isUnknown: hasUnpricedTurn) }
    public var isFinished: Bool { if case .finished = phase { true } else { false } }
    public var outcome: Outcome? { if case .finished(let o) = phase { o } else { nil } }
    /// Time spent working, carried across a resume. Time spent waiting for the user's answers is left out.
    public var wallTimeSeconds: Double {
        guard let startedAt else { return carriedWallSeconds }
        let end = finishedAt ?? clock()
        var waiting = askingSeconds + runningSeconds + pausedSeconds
        if let askStartedAt { waiting += end.timeIntervalSince(askStartedAt) }
        if let runStartedAt { waiting += end.timeIntervalSince(runStartedAt) }
        if let pauseStartedAt { waiting += end.timeIntervalSince(pauseStartedAt) }
        return carriedWallSeconds + max(0, end.timeIntervalSince(startedAt) - waiting)
    }

    /// How long the request has been going as of `now`, for the live header's clock: waits on the user (questions,
    /// being away) are left out, but the app's run counts, so the clock keeps moving while the agent watches it.
    public func activeSeconds(at now: Date) -> Double {
        guard let startedAt else { return carriedWallSeconds }
        let end = finishedAt ?? now
        var waiting = askingSeconds + pausedSeconds
        if let askStartedAt { waiting += end.timeIntervalSince(askStartedAt) }
        if let pauseStartedAt { waiting += end.timeIntervalSince(pauseStartedAt) }
        return carriedWallSeconds + carriedRunningSeconds + max(0, end.timeIntervalSince(startedAt) - waiting)
    }

    /// The counters as of now, for `start(resuming:progress:prompt:)`. The loop flags are current at each checkpoint.
    public var progress: Progress {
        Progress(turns: turns, builds: builds, failedBuilds: failedBuilds, askRounds: askRounds,
                 questionRounds: questionRounds, usage: usage, knownCostUSD: knownCostUSD,
                 hasUnpricedTurn: hasUnpricedTurn, servedModels: servedModels, log: log,
                 lastBuildSucceeded: loopSnapshot.lastBuildSucceeded, dirty: loopSnapshot.dirty,
                 wallTimeSeconds: wallTimeSeconds, runs: runs, lastRun: loopSnapshot.lastRun,
                 runningSeconds: carriedRunningSeconds + runningSeconds,
                 designGuideReads: designGuideReads, docsLookups: docsLookups,
                 downloadCalls: downloadCalls, pageReads: pageReads, webSearches: webSearches,
                 attachmentViews: attachmentViews, addedToApp: addedToApp, screenshots: screenshots,
                 packageAdds: packageAdds, packages: packageRecords, changedProject: loopSnapshot.changedProject)
    }

    @ObservationIgnored let backend: any AgentBackend
    @ObservationIgnored let executor: ProjectToolExecutor
    @ObservationIgnored public let model: AgentModel
    @ObservationIgnored let clock: () -> Date
    @ObservationIgnored let onDelta: @MainActor (AgentDelta) -> Void
    /// The conversation so far. Read it after the run (or from `onCheckpoint`); it isn't observed.
    @ObservationIgnored public internal(set) var messages: [AgentMessage] = []
    @ObservationIgnored let onCheckpoint: @MainActor ([AgentMessage]) -> Void
    /// Nil for one-shot runs, whose asks get an error result instead.
    @ObservationIgnored let askUser: AgentQuestionHandler?
    @ObservationIgnored var askStartedAt: Date?
    @ObservationIgnored let runApp: AgentRunHandler?
    /// The design guide and Apple docs; nil where the tools aren't available (their calls get an error result).
    @ObservationIgnored let reference: AgentReference?
    @ObservationIgnored let web: AgentWeb?
    /// Index in the thread of the user message that began this request. Older web results are stubbed in what the API gets.
    @ObservationIgnored let requestStart: Int
    /// Turns attachment references into image and text blocks in what the API gets; nil where there are none to send.
    @ObservationIgnored let attachments: AttachmentExpander?
    /// Turns screenshot references into the image in what the API gets; nil where screenshots can't be shown.
    @ObservationIgnored let screenshotExpander: ScreenshotExpander?
    /// Fetches `download_asset` files; nil where downloads aren't available (their calls get an error result).
    @ObservationIgnored let assets: (any AssetDownloading)?
    @ObservationIgnored var runStartedAt: Date?
    /// The latest run's report, for the nudge when the agent ends without fixing a crash.
    @ObservationIgnored var lastRunReport: AgentAppRunReport?
    /// Time inside run handlers in this process; wall time subtracts it.
    @ObservationIgnored var runningSeconds = 0.0
    /// Run time from before a resume. Already left out of the carried wall time, so it is only kept for the record.
    @ObservationIgnored var carriedRunningSeconds = 0.0
    @ObservationIgnored var askingSeconds = 0.0
    @ObservationIgnored let foregroundGate: (any AgentForegroundGate)?
    /// The system prompt and tools every request of this run sends; a chat passes its thread's frozen pair.
    @ObservationIgnored let prefix: AgentPrefix
    /// The system prompt as sent: the prefix's, plus `noImagesLine` for a model without image input. The model is fixed
    /// for a thread, so this stays the same on every request.
    var system: String { model.supportsImages ? prefix.system : prefix.system + Self.noImagesLine }
    nonisolated static let noImagesLine = "\n\nThis model can't see images: screenshots and attached images aren't sent to you. "
        + "The run tool still runs the app and returns its text and screen summary."
    /// Requests ask the API to drop unverifiable thinking blocks up front: set by the thread, or once a turn needed it.
    public internal(set) var dropsMismatchedThinking: Bool
    /// Network pauses taken in this run; a connection that keeps failing after the user is back ends as an error.
    @ObservationIgnored var networkPauses = 0
    @ObservationIgnored var turnStartedAt = Date.distantPast
    @ObservationIgnored var pauseStartedAt: Date?
    /// Time spent waiting on the foreground gate in this process. It never overlaps `runningSeconds`: the wait ends
    /// before the run handler starts. Carried wall time already leaves out earlier pauses.
    @ObservationIgnored var pausedSeconds = 0.0
    @ObservationIgnored var carriedWallSeconds = 0.0
    /// `LoopState`'s flags as of the last step or ask; `progress` reads them while `step` holds the live state.
    @ObservationIgnored var loopSnapshot = LoopState()
    /// Results gathered so far for the tool calls of the round in progress.
    @ObservationIgnored var pendingResults: [ContentBlock] = []
    @ObservationIgnored var lastStopReason: StopReason?
    /// Where the context guard trimmed this request (`applyGuard`): set once, then fixed for the rest of the request.
    @ObservationIgnored var guardBoundary: Int?
    @ObservationIgnored var prompt = ""
    @ObservationIgnored var task: Task<Void, Never>?
    var startedAt: Date?
    var finishedAt: Date?
    var knownCostUSD = 0.0
    var hasUnpricedTurn = false

    public init(backend: any AgentBackend, executor: ProjectToolExecutor, model: AgentModel, caps: Caps = Caps(),
                clock: @escaping () -> Date = Date.init, onDelta: @escaping @MainActor (AgentDelta) -> Void = { _ in },
                askUser: AgentQuestionHandler? = nil,
                onCheckpoint: @escaping @MainActor ([AgentMessage]) -> Void = { _ in },
                runApp: AgentRunHandler? = nil, reference: AgentReference? = nil,
                foregroundGate: (any AgentForegroundGate)? = nil, assets: (any AssetDownloading)? = nil,
                web: AgentWeb? = nil, requestStart: Int = 0, prefix: AgentPrefix = .current,
                dropsMismatchedThinking: Bool = false, attachments: AttachmentExpander? = nil,
                screenshots: ScreenshotExpander? = nil) {
        self.attachments = attachments; self.screenshotExpander = screenshots
        self.web = web; self.requestStart = requestStart
        self.prefix = prefix; self.dropsMismatchedThinking = dropsMismatchedThinking
        self.runApp = runApp; self.reference = reference; self.foregroundGate = foregroundGate; self.assets = assets
        self.backend = backend; self.executor = executor; self.model = model
        self.caps = caps; self.clock = clock; self.onDelta = onDelta; self.onCheckpoint = onCheckpoint
        self.askUser = askUser
    }

    // MARK: Control

    /// Starts the run on the runner's own task and returns at once. A runner performs one run; later calls are ignored.
    public func start(prompt: String) { launch(prompt: prompt, thread: nil, progress: nil, pause: nil) }

    /// Like `start(prompt:)`, but continues `messages`, which must already end with the new user message.
    /// The prompt is only recorded (`makeRecord`); it isn't added to the thread.
    public func start(messages: [AgentMessage], prompt: String) { launch(prompt: prompt, thread: messages, progress: nil, pause: nil) }

    /// Continues a request that was paused on a question: `messages` end with the answer's user message, and every
    /// counter and flag is restored from `progress`, so caps and the record carry on as if the run never stopped.
    ///
    /// With `pause`, the request was held back from running the app instead: `messages` end with the assistant message
    /// the pause belongs to, and the run waits on the foreground gate and makes the run it was waiting for first.
    public func start(resuming messages: [AgentMessage], progress: Progress, prompt: String, pause: AgentPause? = nil) {
        launch(prompt: prompt, thread: messages, progress: progress, pause: pause)
    }

    /// Runs to a terminal state. Every entry point uses the one owned task, so `cancel()` works for any, and
    /// cancelling the calling task cancels the run too.
    public func run(prompt: String) async {
        start(prompt: prompt)
        await finish()
    }

    public func run(messages: [AgentMessage], prompt: String) async {
        start(messages: messages, prompt: prompt)
        await finish()
    }

    public func run(resuming messages: [AgentMessage], progress: Progress, prompt: String,
                    pause: AgentPause? = nil) async {
        start(resuming: messages, progress: progress, prompt: prompt, pause: pause)
        await finish()
    }

    func launch(prompt: String, thread: [AgentMessage]?, progress: Progress?, pause: AgentPause?) {
        guard task == nil, case .idle = phase else { return }
        task = Task { await self.execute(prompt: prompt, thread: thread, progress: progress, pause: pause) }
    }

    func finish() async {
        guard let task else { return }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// Cancels the in-flight model call; the run then ends `.cancelled`. A build already running is awaited to
    /// completion first (it doesn't see the cancellation), so cancelling during the build that records the final
    /// allowed failure still ends `.failedBuilds`.
    /// With `inBackground` the log also records that the system ended the request's background task.
    public func cancel(inBackground: Bool = false) {
        if inBackground, !isFinished { append(.stoppedInBackground) }
        task?.cancel()
    }

    func execute(prompt: String, thread: [AgentMessage]?, progress: Progress?, pause: AgentPause?) async {
        self.prompt = prompt
        startedAt = clock()
        if let progress { restore(progress); noteGuardLostOnResume(progress) }
        if let thread {
            // A user message to continue from, or, for a paused request, the assistant message it paused after.
            let resumesPause = pause.map { $0 != .answer } ?? false
            guard thread.last?.role == (resumesPause ? .assistant : .user) else {
                finishedAt = clock()
                phase = .finished(.apiError("invalid thread"))
                return
            }
            messages = thread
        } else {
            messages = [AgentMessage(role: .user, content: [.text(Self.seed(
                prompt, files: executor.fileNames(), approvedDomains: executor.approvedDomains()))])]
        }
        var state = loopSnapshot
        var resuming = pause
        while true {
            let outcome: Outcome?
            if let point = resuming {
                resuming = nil
                outcome = await resume(from: point, &state)
            } else {
                outcome = await step(&state)
            }
            loopSnapshot = state
            if let outcome {
                closeThread()
                onCheckpoint(messages)
                finishedAt = clock()
                phase = .finished(outcome)
                return
            }
        }
    }

    /// Leaves the thread valid to continue after a stop: every `tool_use` gets a `tool_result` (the real ones
    /// gathered so far, "Not run" for the rest), and a refused or cut-off assistant message is dropped.
    func closeThread() {
        guard let last = messages.last, last.role == .assistant else { return }
        let useIDs = last.content.compactMap { block -> String? in
            if case .toolUse(let id, _, _, _) = block { id } else { nil }
        }
        switch lastStopReason {
        case .refusal?:
            messages.removeLast()
            return
        case .maxTokens? where useIDs.isEmpty:
            messages.removeLast()
            return
        default: break
        }
        guard !useIDs.isEmpty else { return }
        let answers = useIDs.map { id in
            pendingResults.first { if case .toolResult(let answered, _, _, _, _) = $0 { answered == id } else { false } }
                ?? .toolResult(toolUseID: id, text: Self.notRun, isError: true)
        }
        pendingResults = []
        messages.append(AgentMessage(role: .user, content: answers))
    }

    /// The outcome as the short label and detail stored in records and thread summaries.
    public var outcomeDescription: (label: String, detail: String?) { Self.describe(outcome) }

    public func makeRecord(threadRequest: Int? = nil, chatID: UUID? = nil, chatTitle: String? = nil) -> AgentRunRecord {
        let (label, detail) = outcomeDescription
        return AgentRunRecord(prompt: prompt, model: model.id, servedModels: servedModels, turns: turns, builds: builds,
                              failedBuilds: failedBuilds, outcome: label, outcomeDetail: detail, usage: usage,
                              estimatedCostUSD: costUSD, wallTimeSeconds: wallTimeSeconds, files: executor.snapshot(),
                              threadRequest: threadRequest, questions: questionRounds.isEmpty ? nil : questionRounds,
                              runs: AgentAppRunSummary.summaries(in: log),
                              designGuideReads: designGuideReads, docsLookups: docsLookups,
                              downloads: AssetDownloadRecord.records(in: log),
                              assetsWritten: AssetWriteRecord.records(in: log), chatID: chatID, chatTitle: chatTitle,
                              networkRequests: NetworkRequestRecord.records(in: log),
                              webReads: WebReadRecord.records(in: log), webSearches: WebSearchRecord.records(in: log),
                              attachments: messages.attachments(inMessageAt: requestStart),
                              addedToApp: AddedToAppRecord.records(in: log), screenshots: ScreenshotRecord.records(in: log),
                              packages: packageRecords.isEmpty ? nil : packageRecords)
    }

    // MARK: Loop

    func restore(_ progress: Progress) {
        turns = progress.turns; builds = progress.builds; failedBuilds = progress.failedBuilds
        runs = progress.runs; carriedRunningSeconds = progress.runningSeconds
        designGuideReads = progress.designGuideReads; docsLookups = progress.docsLookups
        downloadCalls = progress.downloadCalls; pageReads = progress.pageReads; webSearches = progress.webSearches
        attachmentViews = progress.attachmentViews; addedToApp = progress.addedToApp
        screenshots = progress.screenshots
        packageAdds = progress.packageAdds; packageRecords = progress.packages
        askRounds = progress.askRounds; questionRounds = progress.questionRounds; usage = progress.usage
        knownCostUSD = progress.knownCostUSD; hasUnpricedTurn = progress.hasUnpricedTurn
        servedModels = progress.servedModels; log = progress.log
        loopSnapshot = LoopState(lastBuildSucceeded: progress.lastBuildSucceeded, dirty: progress.dirty,
                                 lastRun: progress.lastRun, changedProject: progress.changedProject)
        carriedWallSeconds = progress.wallTimeSeconds
    }

    static let maxNetworkPauses = 3

    struct LoopState {
        var lastBuildSucceeded = false
        /// Files were written or deleted since the last successful build.
        var dirty = false
        var nudged = false
        /// How the latest run of the current build went; a successful build clears it.
        var lastRun: AgentAppRunOutcome?
        var nudgedAboutCrash = false
        /// Any project change this request made (files, assets, icon, name, packages), built or not.
        var changedProject = false
    }

    /// One model turn plus whatever it asks for. Returns the outcome once the run is over, nil to go on.
    func step(_ state: inout LoopState) async -> Outcome? {
        if Task.isCancelled { return .cancelled }
        if turns >= caps.maxTurns {
            // A project that built and hasn't been edited since is a success even if the cap is reached.
            return state.lastBuildSucceeded && !state.dirty ? succeed(Self.launchWithoutCheck(state)) : .turnLimit
        }
        turns += 1
        phase = .thinking(turn: turns)

        let turn: AgentTurn
        do {
            turn = try await requestTurn()
        } catch {
            if Task.isCancelled { return .cancelled }
            switch await pauseForNetwork(after: error, &state) {
            case .retry: turns -= 1; return nil
            case .cancelled: return .cancelled
            case .fail: return Self.outcome(for: error, continuing: messages.containsThinking)
            }
        }
        account(for: turn)
        recordThinkingDrop(of: turn)
        if let full = applyGuard(after: turn) { return full }
        messages.append(AgentMessage(role: .assistant, content: turn.content))
        lastStopReason = turn.stopReason

        switch turn.stopReason {
        case .toolUse, .maxTokens: return await runTools(of: turn, &state)
        // No server tools are offered, so the API shouldn't pause a turn. Continuing would need an assistant-last
        // request (a prefill), which ClaudeRequest rejects, so this ends the run instead of calling again.
        // (Supersedes the spec's "call again with no new user message".)
        case .pauseTurn: return .apiError("unexpected pause_turn")
        case .refusal(let category): return .refused(category: category)
        case .endTurn: return await finishOrNudge(&state)
        case .other(let reason): return .apiError("unexpected stop reason: \(reason)")
        }
    }

    /// Logged once, when the thread first needs it; after that every request drops up front and says nothing.
    private func recordThinkingDrop(of turn: AgentTurn) {
        guard let drop = turn.thinkingDrop else { return }
        if !dropsMismatchedThinking { append(.thinkingDropped(detail: drop.detail)) }
        dropsMismatchedThinking = true
    }

    /// Calls the backend and delivers its deltas to `onDelta` on the main actor, in order, all before returning.
    /// The backend may call its delta closure from any thread; the stream is what hops them over safely.
    func requestTurn() async throws -> AgentTurn {
        turnStartedAt = clock()
        let (deltas, continuation) = AsyncStream.makeStream(of: AgentDelta.self)
        let delivery = Task { @MainActor in
            for await delta in deltas { self.onDelta(delta) }
        }
        defer { continuation.finish() }
        do {
            let turn = try await backend.turn(system: system, messages: await apiMessages(),
                                              tools: prefix.tools,
                                              dropMismatchedThinking: dropsMismatchedThinking,
                                              onDelta: { continuation.yield($0) })
            continuation.finish()
            await delivery.value
            return turn
        } catch {
            continuation.finish()
            await delivery.value
            throw error
        }
    }

    /// The thread as the API gets it: earlier requests compacted (`APIHistory`), then attachment and screenshot
    /// references expanded into image and text blocks. `messages` itself keeps everything, with only references.
    private func apiMessages() async -> [AgentMessage] {
        let compacted = APIHistory.compact(messages, requestStart: requestStart, guardBoundary: guardBoundary)
        let images = model.supportsImages
        let attached = if let attachments { await attachments.expand(compacted, supportsImages: images) } else { compacted }
        return screenshotExpander?.expand(attached, supportsImages: images) ?? attached
    }

    func runTools(of turn: AgentTurn, _ state: inout LoopState) async -> Outcome? {
        let calls = turn.content.compactMap { block -> (id: String, name: String, input: JSONValue?)? in
            if case .toolUse(let id, let name, let input, _) = block { (id, name, input) } else { nil }
        }
        guard !calls.isEmpty else {
            return .apiError(turn.stopReason == .maxTokens ? "output cut off" : "the model stopped for tool use without a tool call")
        }
        pendingResults = []
        // A turn that hit max_tokens inside its last block may have stopped inside that call, whose input can still
        // parse: never run it. A turn that ran out in text after its calls has complete calls.
        var cutOff: String?
        if turn.stopReason == .maxTokens, case .toolUse(let id, _, _, _)? = turn.content.last { cutOff = id }
        return await runCalls(calls, resumingAt: nil, cutOff: cutOff, &state)
    }

    /// Continues a request that was held back from running the app, as if the pause had never happened.
    func resume(from point: AgentPause, _ state: inout LoopState) async -> Outcome? {
        switch point {
        case .answer:
            return .apiError("a question can't be resumed here")
        case .finalCheck:
            lastStopReason = .endTurn
            return await finishOrNudge(&state)
        case .run(let callID, let partial):
            guard let last = messages.last, last.role == .assistant else { return .apiError("invalid thread") }
            let calls = last.content.compactMap { block -> (id: String, name: String, input: JSONValue?)? in
                if case .toolUse(let id, let name, let input, _) = block { (id, name, input) } else { nil }
            }
            guard calls.contains(where: { $0.id == callID }) else { return .apiError("invalid thread") }
            lastStopReason = .toolUse
            pendingResults = partial.map {
                .toolResult(toolUseID: $0.toolUseID, text: $0.text, isError: $0.isError, attachment: $0.attachment,
                            screenshots: $0.screenshots)
            }
            return await runCalls(calls, resumingAt: callID, &state)
        }
    }


    // MARK: Running the app

    enum RunStep {
        case result(text: String, isError: Bool, screenshots: [ScreenshotRef] = [])
        case stop(Outcome)
    }

    /// The `run` tool. Refusals are error results the model can act on; a cancelled handler ends the run.
    func runTool(seconds: Int, screenshot: Bool, steps: [AgentRunStep] = [], callID: String,
                 _ state: inout LoopState) async -> RunStep {
        guard state.lastBuildSucceeded && !state.dirty else { return .result(text: AgentAppRunResultText.buildFirst, isError: true) }
        guard runs < caps.maxRuns else { return .result(text: AgentAppRunResultText.capReached(caps.maxRuns), isError: true) }
        guard runApp != nil else {
            let report = AgentAppRunReport(outcome: .unavailable, detail: AgentAppRunResultText.unavailableHere)
            return .result(text: AgentAppRunResultText.text(report), isError: false)
        }
        let capped = screenshot && screenshots >= caps.maxScreenshots
        let request = AgentAppRunRequest(seconds: seconds, isFinal: false, screenshot: screenshot && !capped, steps: steps)
        switch await performRun(request, callID: callID, &state) {
        case .cancelled: return .stop(.cancelled)
        case .needsBuild:
            state.lastBuildSucceeded = false
            return .result(text: AgentAppRunResultText.buildFirst, isError: true)
        case .report(let report, let images):
            if capped && images == nil {
                let text = ScreenshotResult.make(base: AgentAppRunResultText.text(report), capture: nil, capReached: true,
                                                 limit: caps.maxScreenshots).text
                return .result(text: text, isError: false)
            }
            return .result(text: images?.text ?? AgentAppRunResultText.text(report), isError: false,
                           screenshots: images?.refs ?? [])
        }
    }

    /// The pictures a run brought back: the result text, the images the model gets and the frames for the record.
    struct RunImages: Equatable {
        let text: String
        let refs: [ScreenshotRef]
        let records: [ScreenshotRecord]
    }

    enum RunAttempt {
        /// `images` is set when the run brought pictures back or asked for one: the result text and what the model sees.
        case report(AgentAppRunReport, images: RunImages?)
        case cancelled
        /// The handler holds no build of this request to run (the request was resumed in a new process).
        case needsBuild
    }

    /// Runs the handler with the phase, checkpoint and bookkeeping a run needs. The handler's whole duration (launch
    /// and watch window) is left out of the wall time, like waiting on a question.
    func performRun(_ request: AgentAppRunRequest, callID: String?, _ state: inout LoopState) async -> RunAttempt {
        guard let runApp else { return .cancelled }
        // Recorded from the wait until the handler returns, so a kill while the app runs reloads as a resumable run
        // that still holds the results of the calls before it, instead of closing them as "Not run".
        pausePoint = callID.map { .run(toolUseID: $0, partialResults: partialResults()) } ?? .finalCheck
        defer { pausePoint = nil }
        if let foregroundGate {
            guard await waitForForeground(foregroundGate, reason: request.isFinal ? .finalCheck : .run,
                                          &state) else { return .cancelled }
        }
        phase = .runningApp
        loopSnapshot = state
        onCheckpoint(messages)
        let started = clock()
        runStartedAt = started
        let report: AgentAppRunReport
        do { report = try await runApp(request) } catch is CancellationError {
            endRun(since: started)
            return .cancelled
        } catch AgentAppRunError.noRequestBuild {
            endRun(since: started)
            return .needsBuild
        } catch {
            report = AgentAppRunReport(outcome: .unavailable, detail: error.localizedDescription)
        }
        endRun(since: started)
        if Task.isCancelled { return .cancelled }
        runs += 1
        state.lastRun = report.outcome
        lastRunReport = report
        let images = runImages(request, report)
        let refs = images?.refs ?? [], records = images?.records ?? []
        append(.ranApp(outcome: report.outcome, ranForMs: report.ranForMs, final: request.isFinal,
                       screenshot: refs.first, shot: records.first,
                       steps: report.steps.isEmpty ? nil : report.steps.map { AgentStepLine(step: $0.step, status: $0.status) },
                       extraScreenshots: refs.count > 1 ? Array(refs.dropFirst()) : nil,
                       hangMs: report.diagnostics?.longestHang?.ms, peakBytes: report.diagnostics?.peakDeltaBytes,
                       extraShots: records.count > 1 ? Array(records.dropFirst()) : nil))
        return .report(report, images: images)
    }

    /// A plain run keeps the single-screenshot rules (one per call, counted when asked for). A run with steps (P-11)
    /// sends up to `ScreenshotResult.perCallLimit` images and counts each one against the request's limit.
    private func runImages(_ request: AgentAppRunRequest, _ report: AgentAppRunReport) -> RunImages? {
        let base = AgentAppRunResultText.text(report)
        guard !report.steps.isEmpty || !report.shots.isEmpty else {
            guard request.screenshot else { return nil }
            screenshots += 1
            let shot = ScreenshotResult.make(base: base, capture: report.shot, capReached: false, limit: caps.maxScreenshots)
            return RunImages(text: shot.text, refs: shot.ref.map { [$0] } ?? [], records: shot.record.map { [$0] } ?? [])
        }
        let captures = (request.screenshot ? [report.shot].compactMap { $0 } : []) + report.shots
        let multi = ScreenshotResult.make(base: base, captures: captures, expected: true, used: screenshots,
                                          limit: caps.maxScreenshots)
        screenshots += multi.refs.count
        return RunImages(text: multi.text, refs: multi.refs, records: multi.records)
    }

    func partialResults() -> [AgentPartialResult] {
        pendingResults.compactMap { block in
            if case .toolResult(let id, let text, let isError, let attachment, let screenshots) = block {
                AgentPartialResult(toolUseID: id, text: text, isError: isError, attachment: attachment, screenshots: screenshots)
            } else { nil }
        }
    }

    enum NetworkPause { case retry, cancelled, fail }

    /// A connection error from a call the app was away for was most likely the suspension: hold the request until the
    /// user is back (the gate's wait), then call again. Any other failure, or a connection that keeps failing, ends the run.
    func pauseForNetwork(after error: any Error, _ state: inout LoopState) async -> NetworkPause {
        guard let foregroundGate, let failure = error as? AgentError, failure.isTransientNetwork,
              networkPauses < Self.maxNetworkPauses, await foregroundGate.wasAway(since: turnStartedAt) else { return .fail }
        networkPauses += 1
        append(.pausedForNetwork(detail: failure.localizedDescription))
        return await waitForForeground(foregroundGate, reason: .network, &state) ? .retry : .cancelled
    }

    /// Holds the request at `point` until the gate opens. The checkpoint is taken first, so a relaunch during the
    /// wait can resume it; the wait is left out of wall time and adds no turns. False means the wait was cancelled.
    func waitForForeground(_ gate: any AgentForegroundGate, reason: AgentPauseReason,
                                   _ state: inout LoopState) async -> Bool {
        phase = .paused(reason)
        loopSnapshot = state
        onCheckpoint(messages)
        let started = clock()
        pauseStartedAt = started
        defer {
            pausedSeconds += clock().timeIntervalSince(started)
            pauseStartedAt = nil
        }
        do { try await gate.waitUntilReady(for: reason) } catch {
            // The gate only throws for cancellation; anything else leaves no way to show the app, so it ends the same way.
            phase = .tool(name: "run")
            return false
        }
        if Task.isCancelled { phase = .tool(name: "run"); return false }
        return true
    }

    func endRun(since start: Date) {
        runningSeconds += clock().timeIntervalSince(start)
        runStartedAt = nil
        phase = .tool(name: "run")
    }

    /// The request is ending with a build that hasn't been edited since. Make the final check unless the agent's
    /// own run already covered it, and decide what the host does with the app.
    func finishBuilt(_ state: inout LoopState) async -> Outcome? {
        switch state.lastRun {
        case nil:
            guard runApp != nil, runs < caps.maxRuns else { return succeed(.needed) }
            let request = AgentAppRunRequest(seconds: Self.finalCheckSeconds, isFinal: true)
            let report: AgentAppRunReport
            switch await performRun(request, callID: nil, &state) {
            case .cancelled: return .cancelled
            case .needsBuild:
                // Nothing of this request is built in this process: ask for a build, once, then check that one.
                state.lastBuildSucceeded = false
                guard !state.nudged else { return .endedWithoutBuild }
                state.nudged = true
                messages.append(AgentMessage(role: .user, content: [.text(AgentAppRunResultText.buildFirst)]))
                return nil
            case .report(let made, _): report = made
            }
            switch report.outcome {
            case .running: return succeed(report.leftOpen ? .leftOpen : .none)
            case .crashed, .launchFailed:
                // This message is the crash's one nudge: ending again unfixed finishes without a second one.
                state.nudgedAboutCrash = true
                messages.append(AgentMessage(role: .user, content: [.text(AgentAppRunResultText.finalCheckCrashed(report))]))
                return nil
            case .stoppedByUser: return succeed(.none)
            case .unavailable: return succeed(.needed)
            }
        case .running?, .unavailable?:
            return succeed(.needed)
        case .stoppedByUser?:
            return succeed(.none)
        case .crashed?, .launchFailed?:
            guard !state.nudgedAboutCrash else { return succeed(.none) }
            state.nudgedAboutCrash = true
            messages.append(AgentMessage(role: .user, content: [.text(AgentAppRunResultText.unfixedCrash(lastRunReport))]))
            return nil
        }
    }

    func succeed(_ launch: EndLaunch) -> Outcome {
        endLaunch = launch
        return .succeeded(launched: launch != .none)
    }

    /// What to do with the app when the request ends without a final check (the turn cap): a crashed or stopped run
    /// is not launched again.
    static func launchWithoutCheck(_ state: LoopState) -> EndLaunch {
        switch state.lastRun {
        case nil, .running?, .unavailable?: .needed
        case .crashed?, .launchFailed?, .stoppedByUser?: .none
        }
    }

    // MARK: Bookkeeping

    func account(for turn: AgentTurn) {
        usage = usage + turn.usage
        if !servedModels.contains(turn.servedModel) { servedModels.append(turn.servedModel) }
        let cost = PriceBook.cost(of: turn, chat: model)
        if let cost { knownCostUSD += cost } else { hasUnpricedTurn = true }
        append(.turnUsage(turn: turns, usage: turn.usage, costUSD: cost))
    }

    @discardableResult
    func append(_ kind: AgentLogEntry.Kind) -> AgentLogEntry {
        let entry = AgentLogEntry(id: log.count, kind: kind)
        log.append(entry)
        return entry
    }

    static func target(of tool: ToolCall) -> String? {
        switch tool {
        case .readFile(let name), .writeFile(let name, _), .editFile(let name, _), .deleteFile(let name): name
        case .writeAsset(let name, _, _), .downloadAsset(_, let name), .viewAttachment(let name): name
        case .addToApp(let attachment, _): attachment
        case .addPackage(let url, _): url
        case .removePackage(let name): name
        case .grepFiles(let query): query.pattern
        case .updateNotes: nil
        case .listFiles, .build, .setAppIcon, .renameApp, .setBuildSetting, .askUser, .requestNetworkAccess, .run, .designGuide, .appleDocs, .readPage, .webSearch: nil
        }
    }

    static func seed(_ prompt: String, files: [String], approvedDomains: [String]) -> String {
        let listing = "Build this iOS app:\n\n\(prompt)\n\nThe project currently contains these files:\n"
            + files.map { "- \($0)" }.joined(separator: "\n")
        return [listing, AgentChatMessage.approvedDomainsLine(for: approvedDomains)].compactMap { $0 }.joined(separator: "\n\n")
    }

    static func outcome(for error: any Error, continuing: Bool) -> Outcome {
        switch error {
        case is CancellationError: .cancelled
        case let e as AgentError:
            switch e {
            case .unauthorized: .needsKey
            case .missingKey: .missingKey
            case .http where e.isPromptTooLong: .contextFull
            case .http where continuing && e.isThinkingSignatureRejection:
                .newChatNeeded(detail: e.apiMessage)
            case .http(_, let body): .apiError(body)
            case .cancelled: .cancelled
            default: .apiError(e.localizedDescription)
            }
        default: .apiError(error.localizedDescription)
        }
    }

    static func describe(_ outcome: Outcome?) -> (label: String, detail: String?) {
        switch outcome {
        case nil: ("incomplete", nil)
        case .succeeded: ("succeeded", nil)
        case .failedBuilds(let diagnostics): ("failed_builds", BuildFeedback.format(diagnostics))
        case .turnLimit: ("turn_limit", nil)
        case .refused(let category): ("refused", category)
        case .needsKey: ("needs_key", nil)
        case .missingKey: ("missing_key", nil)
        case .apiError(let message): ("api_error", message)
        case .buildUnavailable(let reason): ("build_unavailable", reason)
        case .cancelled: ("cancelled", nil)
        case .endedWithoutBuild: ("ended_without_build", nil)
        case .answered: ("answered", nil)
        case .newChatNeeded(let detail): ("new_chat_needed", detail)
        case .contextFull: ("context_full", nil)
        }
    }

    /// The labels of outcomes the chat can't continue from; their card offers New Chat.
    nonisolated static let chatEndingLabels: Set<String> = ["new_chat_needed", "context_full"]
}
