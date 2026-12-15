import Foundation
import Observation

/// One ongoing agent chat for a project: loads and saves its thread, snapshots the files before each request,
/// runs the request on a fresh `AgentRunner`, and undoes the last request's file changes.
///
/// The API key never reaches this type: the injected backend factory owns it.
@MainActor @Observable
public final class AgentChat {
    /// Above this many context tokens the UI suggests starting a New chat (the API window is 1M).
    public static let newChatSuggestedAboveTokens = 150_000
    /// What the thread is told after the user restores a checkpoint.
    public static func restoredNote(label: String) -> String {
        "Restored checkpoint '\(label)': the user reverted the project, so the files, assets and packages are back to that state."
    }
    public static let undoNote = "The user reverted your last changes; files are back to the previous state."

    /// The chat so far; nil until it is loaded, started by `send`, or created by `newChat`.
    public internal(set) var thread: AgentThread?
    /// The runner of the latest request. It stays after the request finishes, so its log can be shown.
    public private(set) var currentRunner: AgentRunner?
    public private(set) var isRunning = false
    /// A fresh-context review is running (see `review(requestIndex:)`). It and a request never run together: every entry
    /// point that changes the thread checks `isBusy`.
    public internal(set) var isReviewing = false
    public var isBusy: Bool { isRunning || isReviewing }
    /// What the running review has cost so far; nil when none runs. The header total adds it, as it adds a runner's.
    public internal(set) var reviewLiveCost: ChatCostTotal.Live?
    /// What the request or review in flight has cost so far, for the header total; nil when none runs. `currentRunner`
    /// outlives its request, so it counts only while `isRunning` and while its request has no summary in the thread yet.
    public var liveCost: ChatCostTotal.Live? {
        if isRunning, let runner = currentRunner, let active = activeRequest, (thread?.requests.count ?? 0) <= active.index {
            return runner.liveCost
        }
        return isReviewing ? reviewLiveCost : nil
    }
    /// The questions the agent is waiting on, whether its runner is live or the chat was reloaded mid-ask.
    public private(set) var pendingAsk: AgentQuestionBatch?
    /// Set by `discard`: every later save is skipped.
    @ObservationIgnored private var isDiscarded = false
    /// What a chat reloaded mid-request waits for besides answers: the foreground, to run the app. It is set only when
    /// there is no live runner; a live runner reports the same through its phase.
    public private(set) var pendingPause: AgentPause?
    /// A request that was cut short and left nothing but its messages (the app was killed mid-run). The chat offers to
    /// continue it; typing a new message gives it up instead.
    public private(set) var interrupted: AgentInterruptedRequest?
    /// The index the next request's summary will get: after the interrupted request when a message is typed over one that
    /// had been replied to (it stays as a request that didn't finish), in its place when it never was.
    public var nextRequestIndex: Int {
        guard let thread else { return 0 }
        guard let open = interrupted?.open else { return thread.requests.count }
        return thread.messages.count > open.firstMessageIndex + 1 ? open.index + 1 : open.index
    }
    public var isAwaitingAnswer: Bool { pendingAsk != nil }
    /// The latest request, when it failed on an API error and Retry can resume it. Same lock as sending: nothing may be
    /// running, asking or paused.
    public var retryableRequest: AgentFailedRequest? {
        guard !isBusy, pendingAsk == nil, pendingPause == nil, interrupted == nil else { return nil }
        return thread?.failedRequest
    }
    public var canRetry: Bool { retryableRequest != nil }
    /// Set while the request is held back from running the app, whether its runner is live or the chat was reloaded.
    public var pausedFor: AgentPauseReason? {
        if isRunning, case .paused(let reason)? = currentRunner?.phase { return reason }
        switch pendingPause {
        case .run?: return .run
        case .finalCheck?: return .finalCheck
        default: return nil
        }
    }
    /// The last failure to write the thread, if any. A failed write never aborts a running request.
    public private(set) var persistError: String?
    public var canUndo: Bool { !isBusy && interrupted == nil && pendingAsk == nil && pendingPause == nil && hasSnapshot }
    /// Said to the model when a continued request's last message is its own, so the next turn has a user message to answer.
    static let continueNote = "The app was closed before you finished. Continue from where you left off."
    /// The long-chat banner: past the threshold, unless the last request's card already offers New Chat.
    public var suggestsNewChat: Bool {
        guard let thread, thread.contextTokens > Self.newChatSuggestedAboveTokens else { return false }
        return !(thread.requests.last.map { AgentRunner.chatEndingLabels.contains($0.outcome) } ?? false)
    }

    /// The active chat's sidecar (id, title, counts); nil until the chat's first request has finished (or `ensureMeta`).
    public private(set) var activeMeta: AgentChatMeta?
    /// Names the chat across moves: the archive folder, and the titler's handle on it.
    public var chatID: UUID? { activeMeta?.id }

    private var hasSnapshot: Bool

    @ObservationIgnored private let store: ProjectStore
    @ObservationIgnored private let projectID: UUID
    @ObservationIgnored private let builder: any AgentBuilding
    @ObservationIgnored private let isKnownSymbol: @Sendable (String) -> Bool
    @ObservationIgnored let makeBackend: @MainActor (AgentModel) -> any AgentBackend
    /// A thread's provider and model ID as the model the runner uses: its window, prices and image support.
    @ObservationIgnored let resolveModel: @MainActor (ModelProvider, String) -> AgentModel
    @ObservationIgnored let clock: () -> Date
    @ObservationIgnored private let caps: AgentRunner.Caps
    @ObservationIgnored private let onDelta: @MainActor (AgentDelta) -> Void
    @ObservationIgnored private let persist: (AgentThread) throws -> Void
    @ObservationIgnored private let prepare: @MainActor () throws -> Void
    @ObservationIgnored private let runApp: AgentRunHandler?
    @ObservationIgnored private let foregroundGate: (any AgentForegroundGate)?
    @ObservationIgnored private let reference: AgentReference?
    @ObservationIgnored private let web: AgentWeb?
    @ObservationIgnored private let assets: (any AssetDownloading)?
    @ObservationIgnored private let packages: (any AgentPackageManaging)?
    /// Shared by every request of the chat, so an image is encoded once however many requests send it.
    @ObservationIgnored private let attachmentExpander: AttachmentExpander
    /// Turns the chat's screenshot references into images for the API; nil where screenshots can't be shown.
    @ObservationIgnored private let screenshotExpander: ScreenshotExpander?
    /// What a new thread (or a pre-snapshot one) starts with; the thread keeps it from then on.
    @ObservationIgnored private let currentPrefix: @Sendable () -> AgentPrefix
    @ObservationIgnored let snapshots: AgentSnapshotStore
    @ObservationIgnored private let archive: AgentChatArchive
    @ObservationIgnored private let threadURL: URL
    /// Suspended in the runner's question handler while a live runner waits for the user.
    @ObservationIgnored private var askContinuation: CheckedContinuation<[AgentAnswer], any Error>?
    /// The request in flight, so a checkpoint taken while asking can record where to resume.
    @ObservationIgnored private var activeRequest: ActiveRequest?

    private struct ActiveRequest {
        let index: Int
        let prompt: String
        let firstMessageIndex: Int
        let startedAt: Date
        let snapshotID: Int?
    }

    /// `prepare` runs at the start of every `send`, before the files are hashed or snapshotted (the host flushes the
    /// editor there); if it throws, the send aborts with that error and nothing changes.
    /// `persist` defaults to an atomic write of `agent/thread.json`.
    public init(store: ProjectStore, projectID: UUID, builder: any AgentBuilding,
                isKnownSymbol: @escaping @Sendable (String) -> Bool,
                backend: @escaping @MainActor (AgentModel) -> any AgentBackend,
                resolveModel: @escaping @MainActor (ModelProvider, String) -> AgentModel = { ModelMetadataTable.resolve(provider: $0, id: $1) },
                clock: @escaping () -> Date = Date.init, caps: AgentRunner.Caps = .init(),
                onDelta: @escaping @MainActor (AgentDelta) -> Void = { _ in },
                prepare: (@MainActor () throws -> Void)? = nil,
                persist: ((AgentThread) throws -> Void)? = nil,
                runApp: AgentRunHandler? = nil, reference: AgentReference? = nil,
                foregroundGate: (any AgentForegroundGate)? = nil, assets: (any AssetDownloading)? = nil,
                web: AgentWeb? = nil, packages: (any AgentPackageManaging)? = nil, prefix: @escaping @Sendable () -> AgentPrefix = { .current },
                imageReencoder: any ImageReencoding = ImageIOReencoder(), screenshotStore: (any ScreenshotStore)? = nil) {
        self.screenshotExpander = screenshotStore.map(ScreenshotExpander.init(store:))
        self.attachmentExpander = AttachmentExpander(store: store.attachmentStore(for: projectID), reencoder: imageReencoder)
        self.web = web
        self.packages = packages
        self.currentPrefix = prefix
        self.runApp = runApp; self.reference = reference; self.foregroundGate = foregroundGate; self.assets = assets
        let url = Self.threadURL(store: store, projectID: projectID)
        self.store = store; self.projectID = projectID; self.builder = builder; self.makeBackend = backend; self.resolveModel = resolveModel
        self.clock = clock; self.caps = caps; self.onDelta = onDelta
        self.isKnownSymbol = isKnownSymbol
        self.persist = persist ?? { try Self.write($0, to: url) }
        self.prepare = prepare ?? {}
        self.threadURL = url
        self.snapshots = AgentSnapshotStore(store: store, projectID: projectID)
        let archive = AgentChatArchive(store: store, projectID: projectID)
        // Finish any archive or restore a crash interrupted before anything reads the active slot.
        archive.recover()
        self.archive = archive
        self.activeMeta = archive.activeMeta()
        self.hasSnapshot = snapshots.latestAgent() != nil
    }

    // MARK: Thread file

    public static func threadURL(store: ProjectStore, projectID: UUID) -> URL {
        store.directory(projectID).appendingPathComponent("agent/thread.json")
    }

    public static func write(_ thread: AgentThread, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AgentThreadCodec.encode(thread).write(to: url, options: .atomic)
    }

    /// Reads `thread.json` if there is one. A corrupt file throws and is left untouched; `newChat` clears it.
    public func load() throws {
        guard thread == nil, FileManager.default.fileExists(atPath: threadURL.path) else { return }
        let loaded = try AgentThreadCodec.decode(AgentThreadCodec.read(from: threadURL))
        let (closedOrSame, resume) = loaded.resolvingTail()
        var batch: AgentQuestionBatch?
        var pause: AgentPause?
        switch resume {
        case .question(let asked)?: batch = asked
        case .run?, .finalCheck?: pause = resume?.pause
        case nil: break
        }
        var resolved = closedOrSame
        // Retry only resumes the latest request, and only from the conversation it failed on.
        if let failed = resolved.failedRequest, !resolved.isResumable(failed) { resolved.failedRequest = nil }
        if let paused = loaded.pendingRequest, resolved.pendingRequest == nil { resolved = settling(resolved, after: paused) }
        if resolved != loaded { save(resolved) }
        let open = resume == nil ? resolved.openRequestToResume(fallbackStart: clock()) : nil
        if resume == nil, resolved.openRequest != nil, open == nil {
            resolved.openRequest = nil
            save(resolved)
        }
        thread = resolved
        pendingAsk = batch
        pendingPause = pause
        interrupted = open.map { AgentInterruptedRequest(open: $0, log: resolved.transcriptLog(from: $0.firstMessageIndex)) }
        activeMeta = archive.activeMeta()
    }

    // MARK: Requests

    /// Runs one request to completion and returns its summary. `model` only matters for the first request of a
    /// thread: later requests use the thread's model, because its thinking blocks belong to that model.
    /// Throws before the run starts if the chat can't proceed safely (busy, corrupt thread, no snapshot).
    ///
    /// `attachments` are files already committed to the project's attachment store; the message carries one block each,
    /// ahead of the text, and the thread keeps only their references.
    @discardableResult
    public func send(_ prompt: String, attachments: [AttachmentRef] = [], model: String,
                     provider: ModelProvider = .anthropic) async throws -> AgentRequestSummary {
        guard !isBusy else { throw AgentChatError.busy }
        guard pendingAsk == nil else { throw AgentChatError.awaitingAnswer }
        guard pendingPause == nil else { throw AgentChatError.paused }
        // A request cancelled before it started must leave no snapshot, no thread change and no summary.
        try Task.checkCancellation()
        try prepare()
        try load()
        guard pendingAsk == nil else { throw AgentChatError.awaitingAnswer }
        guard pendingPause == nil else { throw AgentChatError.paused }
        let startedAt = clock()
        var next = thread ?? .new(model: model, provider: provider)
        // A message typed over an interrupted request gives that request up; its prompt is not sent again.
        if interrupted != nil, let open = next.openRequestToResume(fallbackStart: startedAt) { next = next.abandoning(open) }
        // Typing a new message instead of retrying gives the failed request up.
        next.failedRequest = nil
        // Frozen on the first request after the thread exists (or on the first one after an update, for older threads).
        let settings = (try? store.load(projectID).build) ?? .default
        if next.prefix == nil { next.prefix = currentPrefix(); next.buildSettings = settings }
        // The frozen prompt can't change, so a setting changed since the agent was told rides on this message.
        let settingsChange = (next.buildSettings ?? .default) == settings ? nil : settings
        next.buildSettings = settings

        let before = try currentFiles()
        let changes = FileHashes.changes(baseline: next.baselineHashes, current: before.hashes)
        // Numbers come from both the thread's counter and the folder, so manual checkpoints never collide with agent ones.
        let (afterLast, lastOverflow) = (snapshots.latest() ?? -1).addingReportingOverflow(1)
        let snapshotNumber = max(next.nextSnapshot, afterLast)
        let (following, overflow) = snapshotNumber.addingReportingOverflow(1)
        guard !overflow, !lastOverflow else { throw AgentChatError.snapshotCounterExhausted }
        try snapshots.take(n: snapshotNumber, kind: .agent, label: prompt)
        try snapshots.prune()
        next.nextSnapshot = following
        hasSnapshot = true

        // The composed message is the last one whether it started a message or joined a trailing user message.
        let composed = AgentChatMessage.compose(prompt: prompt, files: before.order, userChanged: changes,
                                                approvedDomains: (try? store.load(projectID).allowedDomains) ?? [],
                                                attachments: attachments,
                                                notes: ProjectNotes(projectDir: store.directory(projectID)).read(),
                                                buildSettingsChange: settingsChange)
        next = next.appendingUserContent(attachments.map(ContentBlock.attachment) + [.text(composed)])
        let firstMessageIndex = next.messages.count - 1
        // Saved with the prompt, so a request killed before it finishes is found again instead of lost.
        next.openRequest = AgentOpenRequest(index: next.requests.count, prompt: prompt,
                                            firstMessageIndex: firstMessageIndex, startedAt: startedAt, snapshotID: snapshotNumber)
        do { try persist(next) } catch {
            // Nothing was saved, so the request never happened: don't leave a snapshot for it.
            try? snapshots.remove(n: snapshotNumber)
            hasSnapshot = snapshots.latestAgent() != nil
            throw error
        }
        thread = next
        interrupted = nil
        // The chat is listed from its first request on, not only once that request has finished.
        if next.requests.isEmpty { refreshMeta(for: next) }

        let runner = makeRunner(for: next, requestStart: firstMessageIndex)
        currentRunner = runner
        activeRequest = ActiveRequest(index: next.requests.count, prompt: prompt, firstMessageIndex: firstMessageIndex,
                                      startedAt: startedAt, snapshotID: snapshotNumber)
        isRunning = true
        defer { isRunning = false; activeRequest = nil }
        await runner.run(messages: next.messages, prompt: prompt)
        return try finishRequest(of: runner, prompt: prompt, firstMessageIndex: firstMessageIndex, startedAt: startedAt,
                                 snapshotID: snapshotNumber)
    }

    /// Continues a request a relaunch found cut short, from the messages it saved: the calls it left open are already
    /// closed (as `resolvingTail` does), and the next model turn runs on them. The prompt is not sent again. Returns
    /// that request's summary.
    @discardableResult
    public func continueInterrupted() async throws -> AgentRequestSummary? {
        guard !isBusy, pendingAsk == nil, pendingPause == nil, let open = interrupted?.open, var next = thread else {
            throw AgentChatError.noInterruptedRequest
        }
        try Task.checkCancellation()
        try prepare()
        // Edits made since the crash follow the last message the way `send` reports them; a message of the model's own
        // needs a user message after it.
        let files = try currentFiles()
        let edits = FileHashes.changes(baseline: next.baselineHashes, current: files.hashes)
        let note = AgentChatMessage.userChangeNote(for: edits, order: files.order)
        if next.messages.last?.role == .assistant {
            next = next.appendingUserText([Self.continueNote, note].compactMap { $0 }.joined(separator: "\n\n"))
        } else if let note {
            next = next.appendingUserText(note)
        }
        next.baselineHashes = files.hashes
        next.openRequest = open
        try persist(next)
        thread = next
        interrupted = nil

        let runner = makeRunner(for: next, requestStart: open.firstMessageIndex)
        currentRunner = runner
        activeRequest = ActiveRequest(index: open.index, prompt: open.prompt, firstMessageIndex: open.firstMessageIndex,
                                      startedAt: open.startedAt, snapshotID: open.snapshotID)
        isRunning = true
        defer { isRunning = false; activeRequest = nil }
        let log = next.transcriptLog(from: open.firstMessageIndex)
        let turns = next.messages.dropFirst(open.firstMessageIndex).filter { $0.role == .assistant }.count
        await runner.run(resuming: next.messages, progress: AgentRunner.Progress(turns: turns, knownCostUSD: open.knownCostUSD ?? 0,
                                                        // No saved cost means spend before the crash went unrecorded: unknown.
                                                        hasUnpricedTurn: open.hasUnpricedTurn ?? true, log: log,
                                                        changedProject: next.changedProject(from: open.firstMessageIndex)),
                         prompt: open.prompt)
        return try finishRequest(of: runner, prompt: open.prompt, firstMessageIndex: open.firstMessageIndex,
                                 startedAt: open.startedAt, index: open.index, snapshotID: open.snapshotID)
    }

    /// The runner replays the thread's frozen prefix; a thread saved before prefixes were stored gets the current one.
    private func makeRunner(for thread: AgentThread, requestStart: Int) -> AgentRunner {
        let model = resolveModel(thread.provider, thread.model)
        return AgentRunner(
            backend: makeBackend(model),
            executor: ProjectToolExecutor(store: store, projectID: projectID, builder: builder, isKnownSymbol: isKnownSymbol, packages: packages),
            model: model, caps: caps, clock: clock, onDelta: onDelta,
            askUser: { [weak self] batch in
                guard let self else { throw CancellationError() }
                return try await self.collectAnswers(to: batch)
            },
            onCheckpoint: { [weak self] messages in self?.checkpoint(messages) },
            runApp: runApp, reference: reference, foregroundGate: foregroundGate, assets: assets,
            web: web, requestStart: requestStart, prefix: thread.prefix ?? currentPrefix(), dropsMismatchedThinking: thread.dropsMismatchedThinking,
            attachments: attachmentExpander, screenshots: screenshotExpander)
    }

    /// Cancels the running request, or, when the chat was reloaded mid-ask or mid-pause and has no runner, closes the
    /// pending question or run as "Not run" (keeping the results the request already had) and records the request as
    /// cancelled.
    public func cancel(reason: AgentCancelReason = .user) {
        if isRunning { currentRunner?.cancel(inBackground: reason == .backgroundExpired); return }
        guard pendingAsk != nil || pendingPause != nil, let current = thread else { return }
        pendingAsk = nil
        pendingPause = nil
        var closed = current.pendingRequest.map { settling(current.closingOpenCalls(), after: $0) } ?? current.closingOpenCalls()
        if reason == .backgroundExpired, let pending = current.pendingRequest, var summary = closed.requests.popLast() {
            summary.log.append(AgentLogEntry(id: summary.log.count, kind: .stoppedInBackground))
            closed.requests.append(summary)
            // The system stopped it, so the user can pick it up again with Retry, from the thread as it was closed.
            var progress = pending.progress
            progress.log = summary.log
            if closed.messages.last?.role == .user {
                closed.failedRequest = AgentFailedRequest(index: pending.index, prompt: pending.prompt,
                                                          firstMessageIndex: pending.firstMessageIndex,
                                                          startedAt: pending.startedAt, progress: progress,
                                                          snapshotID: pending.snapshotID)
            }
        }
        closed.openRequest = nil
        thread = closed
        save(closed)
    }

    /// The project is being deleted: stop any run and never write again, so nothing recreates `<id>/agent/` inside the
    /// deleted folder. Unlike `cancel`, a reloaded ask is dropped without being closed and saved.
    public func discard() {
        isDiscarded = true
        pendingAsk = nil
        pendingPause = nil
        currentRunner?.cancel()
    }

    private func checkpoint(_ messages: [AgentMessage]) {
        guard var current = thread else { return }
        current.messages = messages
        current.dropsMismatchedThinking = current.dropsMismatchedThinking || (currentRunner?.dropsMismatchedThinking ?? false)
        current.pendingRequest = pendingRecord()
        // Kept with the open request, so a kill leaves the cost up to this checkpoint (see `abandoning`, and Continue).
        if let runner = currentRunner, current.openRequest != nil {
            current.openRequest?.knownCostUSD = runner.knownCostUSD
            current.openRequest?.hasUnpricedTurn = runner.hasUnpricedTurn
        }
        // Kept current turn by turn, so the header shows the context while a request is still going.
        if let context = currentRunner.flatMap({ Self.contextTokens(in: $0.log) }) { current.contextTokens = context }
        // While the user is asked, the agent's own writes so far become the baseline, so the files that change
        // before the answer arrives are the user's edits alone.
        if current.pendingRequest != nil { current.baselineHashes = (try? currentFiles().hashes) ?? current.baselineHashes }
        thread = current
        save(current)
    }

    /// Where to resume, recorded only while the runner waits for answers or for the foreground.
    private func pendingRecord() -> AgentPendingRequest? {
        guard let runner = currentRunner, let request = activeRequest else { return nil }
        let waiting: AgentPause
        switch runner.phase {
        case .asking: waiting = .answer
        case .paused, .runningApp: guard let point = runner.pausePoint else { return nil }; waiting = point
        default: return nil
        }
        return AgentPendingRequest(index: request.index, prompt: request.prompt,
                                   firstMessageIndex: request.firstMessageIndex, startedAt: request.startedAt,
                                   progress: runner.progress, waitingFor: waiting, snapshotID: request.snapshotID)
    }

    /// A paused request that was closed without finishing gets what `finishRequest` gives a finished one: the files as
    /// they are now become the baseline (the agent's own writes aren't the user's edits), and the context size is
    /// the last turn's.
    private func settling(_ closed: AgentThread, after paused: AgentPendingRequest) -> AgentThread {
        var settled = closed
        settled.baselineHashes = (try? currentFiles().hashes) ?? settled.baselineHashes
        if let context = Self.contextTokens(in: paused.progress.log) { settled.contextTokens = context }
        return settled
    }

    // MARK: Questions

    /// The runner's question handler: shows the batch and suspends until `answer` (or cancellation) resumes it.
    private func collectAnswers(to batch: AgentQuestionBatch) async throws -> [AgentAnswer] {
        try Task.checkCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                askContinuation = continuation
                pendingAsk = batch
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.abandonAsk() }
        }
    }

    private func abandonAsk() {
        let continuation = askContinuation
        askContinuation = nil
        pendingAsk = nil
        continuation?.resume(throwing: CancellationError())
    }

    /// Delivers the user's answers. With a live runner this resumes it and returns nil (the `send` that started the
    /// request returns the summary). After a relaunch there is no runner: the answer is added to the saved thread and
    /// the same request continues in a new one, returning its summary.
    @discardableResult
    public func answer(_ answers: [AgentAnswer]) async throws -> AgentRequestSummary? {
        guard let batch = pendingAsk else { throw AgentChatError.noPendingQuestion }
        if let problem = AskUser.problem(in: answers, for: batch.questions) {
            throw AgentChatError.invalidAnswers(problem)
        }
        // An approval is saved before the request goes on, so the agent never hears "approved" for a domain that
        // isn't in the project's list. A failed save leaves the card up to try again.
        if let approval = batch.approval, batch.isApproved(by: answers) {
            try store.approveDomain(approval.domain, in: projectID)
        }
        if let continuation = askContinuation {
            askContinuation = nil
            pendingAsk = nil
            continuation.resume(returning: answers)
            return nil
        }
        guard !isBusy, var next = thread, let pending = next.pendingRequest else { throw AgentChatError.noPendingQuestion }
        // Edits made since the checkpoint follow the tool_result in the same user message, as `send` reports them.
        let files = try currentFiles()
        var content: [ContentBlock] = [.toolResult(
            toolUseID: batch.toolUseID, text: batch.resultText(for: answers), isError: false)]
        let edits = FileHashes.changes(baseline: next.baselineHashes, current: files.hashes)
        if let note = AgentChatMessage.userChangeNote(for: edits, order: files.order) { content.append(.text(note)) }
        next.messages.append(AgentMessage(role: .user, content: content))
        next.baselineHashes = files.hashes
        next.pendingRequest = nil
        try persist(next)
        thread = next
        pendingAsk = nil

        let runner = makeRunner(for: next, requestStart: pending.firstMessageIndex)
        currentRunner = runner
        activeRequest = ActiveRequest(index: pending.index, prompt: pending.prompt, firstMessageIndex: pending.firstMessageIndex,
                                      startedAt: pending.startedAt, snapshotID: pending.snapshotID)
        isRunning = true
        defer { isRunning = false; activeRequest = nil }
        // The runner counted the round when it asked; the answer arrives only now, so the round is recorded here.
        var progress = pending.progress
        if let approval = batch.approval {
            progress.log.append(AgentLogEntry(id: progress.log.count, kind: .networkAccess(
                domain: approval.domain, approved: batch.isApproved(by: answers))))
        } else {
            let youDecide = answers.filter(\.youDecide).count
            progress.questionRounds.append(QuestionRound(asked: batch.questions.count, answered: batch.questions.count - youDecide))
        }
        await runner.run(resuming: next.messages, progress: progress, prompt: pending.prompt)
        return try finishRequest(of: runner, prompt: pending.prompt, firstMessageIndex: pending.firstMessageIndex,
                                 startedAt: pending.startedAt, index: pending.index, snapshotID: pending.snapshotID)
    }

    // MARK: Retry

    /// Resumes the request that failed on an API error, from where it stopped: the saved messages go to the API
    /// unchanged (so no completed turn, tool call or build is redone), and the request keeps its index, its prompt and
    /// its counters. Returns its summary, which replaces the failed one.
    @discardableResult
    public func retryFailed() async throws -> AgentRequestSummary {
        guard !isBusy else { throw AgentChatError.busy }
        guard pendingAsk == nil else { throw AgentChatError.awaitingAnswer }
        guard pendingPause == nil else { throw AgentChatError.paused }
        try Task.checkCancellation()
        try prepare()
        try load()
        guard pendingAsk == nil else { throw AgentChatError.awaitingAnswer }
        guard pendingPause == nil else { throw AgentChatError.paused }
        guard interrupted == nil, var next = thread, let failed = next.failedRequest, next.isResumable(failed) else {
            throw AgentChatError.noFailedRequest
        }
        // The failed summary goes, and its reviews' cost goes on in the retried one.
        let dropped = next.requests.removeLast()
        next.failedRequest = nil
        next.openRequest = AgentOpenRequest(index: failed.index, prompt: failed.prompt, firstMessageIndex: failed.firstMessageIndex,
                                            startedAt: failed.startedAt, snapshotID: failed.snapshotID,
                                            knownCostUSD: failed.progress.knownCostUSD,
                                            hasUnpricedTurn: failed.progress.hasUnpricedTurn,
                                            replacedReviewCostUSD: dropped.reviewCostCarriedOn.usd,
                                            replacedReviewCostUnknown: dropped.reviewCostCarriedOn.isUnknown ? true : nil)
        try persist(next)
        thread = next

        let runner = makeRunner(for: next, requestStart: failed.firstMessageIndex)
        currentRunner = runner
        activeRequest = ActiveRequest(index: failed.index, prompt: failed.prompt, firstMessageIndex: failed.firstMessageIndex,
                                      startedAt: failed.startedAt, snapshotID: failed.snapshotID)
        isRunning = true
        defer { isRunning = false; activeRequest = nil }
        await runner.run(resuming: next.messages, progress: failed.progress, prompt: failed.prompt)
        return try finishRequest(of: runner, prompt: failed.prompt, firstMessageIndex: failed.firstMessageIndex,
                                 startedAt: failed.startedAt, index: failed.index, snapshotID: failed.snapshotID)
    }

    // MARK: Pauses

    /// Continues a request that was held back from running the app, in a chat reloaded after a relaunch (a live
    /// runner needs nothing: its gate opening resumes it). A new runner takes the saved counters and waits on the
    /// foreground gate, then makes the run it was waiting for, so the request index, caps and wall time carry on.
    /// Returns that request's summary.
    @discardableResult
    public func resumePaused() async throws -> AgentRequestSummary? {
        guard !isBusy, let pause = pendingPause, let next = thread, let pending = next.pendingRequest else {
            throw AgentChatError.noPausedRequest
        }
        pendingPause = nil
        let runner = makeRunner(for: next, requestStart: pending.firstMessageIndex)
        currentRunner = runner
        activeRequest = ActiveRequest(index: pending.index, prompt: pending.prompt, firstMessageIndex: pending.firstMessageIndex,
                                      startedAt: pending.startedAt, snapshotID: pending.snapshotID)
        isRunning = true
        defer { isRunning = false; activeRequest = nil }
        await runner.run(resuming: next.messages, progress: pending.progress, prompt: pending.prompt, pause: pause)
        return try finishRequest(of: runner, prompt: pending.prompt, firstMessageIndex: pending.firstMessageIndex,
                                 startedAt: pending.startedAt, index: pending.index, snapshotID: pending.snapshotID)
    }

    func finishRequest(of runner: AgentRunner, prompt: String, firstMessageIndex: Int,
                       startedAt: Date, index: Int? = nil, snapshotID: Int? = nil) throws -> AgentRequestSummary {
        var current = thread ?? .new(model: runner.model.id, provider: runner.model.provider)
        // A request that changed the project keeps the files as it left them, for a later review.
        if runner.progress.changedProject, let snapshotID { try? snapshots.recordEnd(id: snapshotID) }
        let (label, detail) = runner.outcomeDescription
        let summary = AgentRequestSummary(
            index: index ?? current.requests.count, prompt: prompt, firstMessageIndex: firstMessageIndex,
            outcome: label, outcomeDetail: detail, usage: runner.usage, costUSD: runner.costUSD,
            filesChanged: AgentRequestSummary.changedFiles(in: runner.log), log: runner.log,
            startedAt: startedAt, wallTimeSeconds: runner.wallTimeSeconds,
            questions: runner.questionRounds.isEmpty ? nil : runner.questionRounds,
            runs: AgentAppRunSummary.summaries(in: runner.log),
            designGuideReads: runner.designGuideReads, docsLookups: runner.docsLookups,
            downloads: AssetDownloadRecord.records(in: runner.log), assetsWritten: AssetWriteRecord.records(in: runner.log),
            webReads: WebReadRecord.records(in: runner.log), webSearches: WebSearchRecord.records(in: runner.log),
            attachments: runner.messages.attachments(inMessageAt: firstMessageIndex),
            snapshotID: snapshotID,
            replacedReviewCostUSD: current.openRequest?.replacedReviewCostUSD,
            replacedReviewCostUnknown: current.openRequest?.replacedReviewCostUnknown)
        // A runner that rejected its input before starting holds no messages; keep the history we have.
        if !runner.messages.isEmpty { current.messages = runner.messages }
        current.dropsMismatchedThinking = current.dropsMismatchedThinking || runner.dropsMismatchedThinking
        current.requests.append(summary)
        current.pendingRequest = nil
        current.openRequest = nil
        current.failedRequest = AgentFailedRequest(of: runner, messages: current.messages, index: summary.index, prompt: prompt,
                                                   firstMessageIndex: firstMessageIndex, startedAt: startedAt,
                                                   snapshotID: snapshotID)
        current.baselineHashes = (try? currentFiles().hashes) ?? current.baselineHashes
        // The agent knows the changes it made itself. A change the user made (even mid-request, or before a Retry or
        // Continue) stays unreported, so the next send adds the note.
        current.buildSettings = AgentThread.settings(afterAgentChangesIn: current.messages, from: firstMessageIndex,
                                                     startingWith: current.buildSettings ?? .default)
        if let context = Self.contextTokens(in: runner.log) { current.contextTokens = context }
        thread = current
        save(current)
        refreshMeta(for: current)
        return summary
    }

    // MARK: Undo and reset

    /// Restores the files from before the last request and tells the model. Returns false, doing nothing,
    /// while a request runs. Throws `AgentSnapshotError.nothingToUndo` when no snapshot is left.
    @discardableResult
    public func undo() throws -> Bool {
        guard !isBusy, pendingAsk == nil, pendingPause == nil else { return false }
        try load()
        guard pendingAsk == nil, pendingPause == nil else { return false }
        try snapshots.restoreLatest()
        hasSnapshot = snapshots.latestAgent() != nil
        guard var current = thread else { return true }
        current = current.appendingUserText(Self.undoNote)
        current.failedRequest = nil
        current.baselineHashes = (try? currentFiles().hashes) ?? current.baselineHashes
        thread = current
        save(current)
        return true
    }

    // MARK: Checkpoints

    /// Every checkpoint of this chat, newest first.
    public func checkpoints() -> [Checkpoint] { snapshots.list() }

    /// How many files differ between the project now and checkpoint `id`.
    public func checkpointDiffCount(id: Int) throws -> Int { try snapshots.diffCount(id: id) }

    /// Saves the project's current state as a manual checkpoint. An empty name falls back to the date.
    @discardableResult
    public func saveCheckpoint(name: String) throws -> Checkpoint {
        guard !isBusy else { throw AgentChatError.busy }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? clock().formatted(date: .abbreviated, time: .shortened) : trimmed
        let id = try snapshots.takeNext(kind: .manual, label: label)
        try snapshots.prune()
        return Checkpoint(id: id, meta: snapshots.list().first { $0.id == id }?.meta
                          ?? CheckpointMeta(date: clock(), kind: .manual, label: label))
    }

    /// Deletes one manual checkpoint. Throws `AgentSnapshotError.notDeletable` for the others.
    public func deleteCheckpoint(id: Int) throws {
        guard !isBusy else { throw AgentChatError.busy }
        try snapshots.delete(id: id)
    }

    /// Restores a checkpoint (keeping it, after taking a before-restore one), tells the model and resets its edit
    /// baseline, the way Undo does. Returns false, doing nothing, while a request runs or waits for the user.
    @discardableResult
    public func restoreCheckpoint(id: Int) throws -> Bool {
        guard !isBusy, pendingAsk == nil, pendingPause == nil else { return false }
        try load()
        guard pendingAsk == nil, pendingPause == nil else { return false }
        let result = try snapshots.restore(id: id)
        hasSnapshot = snapshots.latestAgent() != nil
        guard var current = thread else { return true }
        current = current.appendingUserText(Self.restoredNote(label: result.label))
        current.failedRequest = nil
        current.baselineHashes = (try? currentFiles().hashes) ?? current.baselineHashes
        thread = current
        save(current)
        return true
    }

    /// The model the next request runs on: the chat's own once it has a thread (a new chat starts on the default and
    /// may be re-picked until its first request), else a pick held for a project with no thread yet, else `selected`.
    /// The key check and the request must both use this.
    public func nextRequestModel(selected: AgentModel?) -> ModelRef? {
        if let thread { return ModelRef(provider: thread.provider, id: thread.model) }
        return heldPick ?? selected.map { ModelRef(provider: $0.provider, id: $0.id) }
    }

    /// The model picked for a chat that has no thread yet (a project's first chat is created on send). It is the
    /// chat's alone: `nextRequestModel` reports it ahead of the Settings default, and a new chat drops it.
    public private(set) var heldPick: ModelRef?

    /// Whether the chat's model can still be chosen: it has no requests, messages or open request, and nothing is
    /// running, asking, paused or interrupted.
    public var canPickModel: Bool {
        guard !isBusy, pendingAsk == nil, pendingPause == nil, interrupted == nil else { return false }
        guard let thread else { return true }
        return thread.requests.isEmpty && thread.messages.isEmpty && thread.openRequest == nil && thread.pendingRequest == nil
    }

    /// Chooses the model for this chat only (the Settings default is not touched). Sets and saves the empty thread's
    /// model and provider, or holds the pick until the first send creates the thread. Throws `modelLocked` once the
    /// chat has a request.
    public func pickModel(_ model: ModelRef) throws {
        try load()
        guard canPickModel else { throw AgentChatError.modelLocked }
        guard var current = thread else { heldPick = model; return }
        current.model = model.id
        current.provider = model.provider
        thread = current
        save(current)
    }

    /// Starts a fresh chat on `model`. The current chat is kept in the project's chat history (`reopen` brings it
    /// back) unless it has no requests, in which case it is discarded. If it can't be archived this throws and the
    /// chat stays exactly as it was.
    public func newChat(model: String, provider: ModelProvider = .anthropic) throws {
        guard !isBusy else { throw AgentChatError.busy }
        settlePending()
        let discardFailure = try leaveActiveChat()
        resetInMemory(to: .new(model: model, provider: provider))
        if let discardFailure { throw discardFailure }
    }

    /// Makes an archived chat the active one, keeping the current chat in the history. Throws `busy` while a request
    /// runs, `AgentChatArchiveError.unknownChat` for an id that isn't in the history (nothing moves in that case).
    /// A chat that can't be read is still made active and the error rethrown, so it can be deleted or left.
    public func reopen(id: UUID) throws {
        guard !isBusy else { throw AgentChatError.busy }
        guard id != activeMeta?.id else { return }
        guard archive.contains(id: id) else { throw AgentChatArchiveError.unknownChat }
        settlePending()
        _ = try leaveActiveChat()
        resetInMemory(to: nil)
        try archive.restore(id: id)
        activeMeta = archive.activeMeta()
        hasSnapshot = snapshots.latestAgent() != nil
        try load()
    }

    /// Removes an archived chat and its undo history. The active chat isn't deletable here; `newChat` retires it.
    public func deleteArchived(id: UUID) throws {
        guard id != activeMeta?.id else { return }
        try archive.delete(id: id)
    }

    /// The archived chats, newest first.
    public func archivedChats() -> [AgentChatMeta] { archive.list() }

    /// A user's rename. Blank titles are ignored.
    public func rename(id: UUID, title: String) throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try setTitle(chatID: id, title: String(trimmed.prefix(ChatTitle.maxUserLength)), source: .user)
    }

    /// Sets a chat's title wherever it is now (active or archived). A generated title never replaces a user's.
    public func setTitle(chatID id: UUID, title: String, source: TitleSource) throws {
        guard !isDiscarded, try archive.setTitle(id: id, title: title, source: source) else { return }
        if activeMeta?.id == id { activeMeta = archive.activeMeta() }
    }

    /// Gives a chat loaded from before chats had ids (or whose meta was lost) its meta, so it can be titled.
    @discardableResult
    public func ensureMeta() -> AgentChatMeta? {
        if activeMeta == nil, let current = thread, !current.requests.isEmpty { refreshMeta(for: current) }
        return activeMeta
    }

    /// A reloaded question or pause is closed as cancelled first, so an archived chat never holds a pending request
    /// that would resume against files another chat has since changed.
    private func settlePending() {
        guard pendingAsk != nil || pendingPause != nil else { return }
        cancel()
    }

    /// Archives the active chat, or discards it when it has no requests. Throws only if archiving failed, before
    /// anything moved. A discard attempts every step and returns the first failure for the caller to rethrow.
    private func leaveActiveChat() throws -> (any Error)? {
        if thread == nil { try? load() }
        guard FileManager.default.fileExists(atPath: threadURL.path) else {
            // Nothing to keep. Snapshots without a thread explain nothing.
            try? snapshots.removeAll()
            try? FileManager.default.removeItem(at: metaURL)
            return nil
        }
        // Empty means no requests, no messages and no snapshots. A first request killed mid-run has messages and
        // snapshot 0 but no summary: its transcript and undo history are kept.
        guard let current = thread, current.requests.isEmpty, current.messages.isEmpty, snapshots.available().isEmpty else {
            let id = activeMeta?.id ?? UUID()
            var meta = thread.map { AgentChatMeta.derived(from: $0, id: id, keeping: activeMeta, now: clock()) }
                ?? AgentChatMeta(id: id, title: activeMeta?.title, titleSource: activeMeta?.titleSource,
                                 createdAt: clock(), updatedAt: clock(), requestCount: 0)
            if meta.title == nil, let thread, let prompt = ChatTitle.firstPrompt(in: thread) {
                (meta.title, meta.titleSource) = (ChatTitle.fallback(prompt: prompt), .prompt)
            }
            try archive.archiveActive(meta: meta)
            return nil
        }
        // Snapshots go first, so a failure part-way never leaves snapshots without the thread that explains them.
        var failure: (any Error)?
        do { try snapshots.removeAll() } catch { failure = error }
        do { try FileManager.default.removeItem(at: threadURL) } catch { failure = failure ?? error }
        try? FileManager.default.removeItem(at: metaURL)
        return failure
    }

    private func resetInMemory(to fresh: AgentThread?) {
        hasSnapshot = snapshots.latestAgent() != nil
        persistError = nil
        currentRunner = nil
        pendingAsk = nil
        pendingPause = nil
        interrupted = nil
        activeMeta = nil
        heldPick = nil
        thread = fresh
    }

    // MARK: Helpers

    func save(_ thread: AgentThread) {
        guard !isDiscarded else { return }
        do { try persist(thread); persistError = nil } catch { persistError = error.localizedDescription }
    }

    private var metaURL: URL { threadURL.deletingLastPathComponent().appendingPathComponent("meta.json") }

    /// Rewrites `agent/meta.json` from the thread, keeping the chat's id and title. A chat from before ids gets one here.
    private func refreshMeta(for thread: AgentThread) {
        guard !isDiscarded else { return }
        var meta = AgentChatMeta.derived(from: thread, id: activeMeta?.id ?? UUID(), keeping: activeMeta, now: clock())
        // Until a title is generated the chat is named by its prompt, so it is never "Untitled" in the list.
        if meta.title == nil, let prompt = ChatTitle.firstPrompt(in: thread) {
            (meta.title, meta.titleSource) = (ChatTitle.fallback(prompt: prompt), .prompt)
        }
        do { try archive.writeActiveMeta(meta); activeMeta = meta } catch { persistError = error.localizedDescription }
    }

    private func currentFiles() throws -> (order: [String], hashes: [String: String]) {
        let order = try store.load(projectID).fileOrder
        var contents: [String: String] = [:]
        for name in order { contents[name] = try store.read(file: name, in: projectID) }
        return (order, FileHashes.compute(contents))
    }

    /// The input side of the most recent turn: the context the next request starts from.
    private static func contextTokens(in log: [AgentLogEntry]) -> Int? {
        for entry in log.reversed() {
            if case .turnUsage(_, let usage, _) = entry.kind { return usage.context }
        }
        return nil
    }
}
