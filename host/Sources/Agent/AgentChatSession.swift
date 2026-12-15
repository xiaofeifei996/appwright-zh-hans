import EditRunKit
import Foundation
import Observation

/// What the project editor gives the chat so it can keep the editor and the files on disk in step.
@MainActor
protocol AgentEditorHooks: AnyObject {
    /// Writes any unsaved edits to disk now. False if some couldn't be saved; the request is then not sent.
    @discardableResult func flush() -> Bool
    /// Re-reads the project from disk. A buffer that failed to save is kept, never discarded.
    func reload()
}

/// The agent chat of one project, as the UI sees it. Wraps `AgentChat` (thread, snapshots, undo) with the host's
/// side: streaming text, run files, the key, the editor and the guest launch.
///
/// # API for the chat sheet
/// Get it from `env.agentChats.session(for: project)`. One instance lives per project, owned by the environment,
/// so closing and reopening the sheet shows the same chat, and a request keeps running with the sheet closed.
/// - Call `load()` when the sheet or editor appears: it reads `thread.json` and sets `unusableReason` if it is damaged.
/// - Set `editor` from the project screen (the reference is weak). The session flushes the editor before a request
///   (a failed flush aborts the send with `lastError`, keeping the unsaved text) and reloads it after each file
///   write, at the end of a request, and after Undo.
/// - **Actions** (all return at once; none is tied to a view's lifetime): `send(_:)`, `answer(_:)`, `cancel()` (the
///   only way a request stops, besides finishing), `undo()`, `newChat()`, `reopen(_:)`, `deleteChat(_:)`, `renameChat(_:_:)`.
/// - **Chats:** `chats` lists this project's chats (the current one first, then the archived ones, newest first).
///   `newChat()` keeps the current chat there; `reopen(_:)` swaps one back in. There is still exactly one active chat.
/// - **Questions:** while the agent waits for answers, `pendingAsk` holds its questions (also after a relaunch, when
///   no request is running). Show the cards, then call `answer(_:)` or `cancel()`. `isEditorLocked` (a request runs
///   *or* a question waits) is what makes the editor read-only.
/// - **State to render:**
///   - `isRunning`: a request is in flight. Make the editor read-only, disable Build, and turn Send into Cancel.
///   - `chat.thread` (nil before the first load): `model` (the thread's fixed model ID), `messages`, `requests`
///     (per-request `AgentRequestSummary`: show `prompt`, `outcome`, `outcomeDetail`, `costUSD`, `filesChanged`,
///     `log`; don't use `firstMessageIndex`) and `contextTokens`.
///   - `chat.currentRunner`: the latest request's live `log`, `phase` and `outcome` (nil after New chat).
///     `stream` is the current turn's streaming text. `outcomeSummary` presents the latest request's outcome.
///   - `chat.canUndo`, `chat.suggestsNewChat` (above 150K tokens: show the banner).
///   - `needsKey`: no API key; offer Settings. `unusableReason`: the thread is damaged or invalid; show the text
///     with a "New chat" action. `lastError`, `recordError`, `chat.persistError`: show as non-blocking notices.
/// - The key is read from the Keychain at the start of every request and is never stored on this object.
@MainActor @Observable
final class AgentChatSession {
    let projectID: UUID
    let projectName: String
    let chat: AgentChat
    /// Files handed to this chat from outside it (the run bar's screenshot), waiting for the composer to take them.
    let incoming = IncomingAttachments()
    private(set) var stream = AgentStreamText()
    /// A request is in flight, from the moment `send` accepts it until its run files are written.
    private(set) var isRunning = false
    /// The request a fresh-context review is running for (see `AgentChatSession+Review`). A review and a request never
    /// run together: each refuses to start while the other runs.
    internal(set) var reviewingIndex: Int?
    /// Why a request's last review failed, by request index; cleared when it is tried again.
    internal(set) var reviewErrors: [Int: String] = [:]
    @ObservationIgnored var reviewTask: Task<Void, Never>?
    var isReviewing: Bool { reviewingIndex != nil }
    /// A request runs or a review does.
    var isBusy: Bool { isRunning || isReviewing }
    /// The questions the agent is waiting on, including one restored from the saved thread after a relaunch.
    var pendingAsk: AgentQuestionBatch? { chat.pendingAsk }
    /// The editor and file changes stay locked while a request runs and while the agent waits for answers.
    var isEditorLocked: Bool { isBusy || pendingAsk != nil || pendingPause != nil }
    /// A request a relaunch found cut short, which Continue picks up.
    var interrupted: AgentInterruptedRequest? { chat.interrupted }
    /// What a chat reloaded mid-request waits for besides answers: the app open on the sheet, to run the app.
    var pendingPause: AgentPause? { chat.pendingPause }
    internal(set) var needsKey = false
    /// Whether requests can keep running in the background on this install, once a request has found out.
    internal(set) var backgroundAvailability = BackgroundAvailability.unknown
    /// What the user has chosen or typed for the pending questions. It lives here, not in the sheet, so closing and
    /// reopening the sheet keeps it.
    var answerDraft = AgentAnswerDraft(questions: [])
    /// Set when the saved thread can't be used. Cleared by `newChat()`.
    private(set) var unusableReason: String?
    /// The technical reason behind `unusableReason`, for the Copy Details button; never shown as the message.
    private(set) var unusableDetail: String?
    internal(set) var lastError: String?
    /// Set when a run file couldn't be written; the request itself is unaffected.
    private(set) var recordError: String?
    /// The request in flight, from `send` until its summary is in the thread: its prompt and the index its
    /// summary will get. The history shows it as a live entry until `chat.thread.requests` reaches that index.
    private(set) var pending: PendingRequest?
    /// Set by a successful Undo and cleared by the next request: the latest outcome no longer describes the files.
    private(set) var didUndo = false
    /// Steering text a request ended without delivering, for the composer to take (`takeReturnedDraft`): the request
    /// was cancelled or failed, so the user decides what to do with it.
    internal(set) var returnedDraft: String?
    /// The archived chats, newest first. Refreshed after every chat operation and title.
    private(set) var archivedChats: [AgentChatMeta] = []

    struct ChatEntry: Identifiable, Equatable {
        let meta: AgentChatMeta
        let isCurrent: Bool
        var id: UUID { meta.id }
    }

    /// This project's chats: the current one (once it has a request) first, then the archived ones.
    var chats: [ChatEntry] {
        (chat.activeMeta.map { [ChatEntry(meta: $0, isCurrent: true)] } ?? [])
            + archivedChats.map { ChatEntry(meta: $0, isCurrent: false) }
    }

    /// Chats can be swapped, deleted from the list and renamed only while nothing is running or waiting.
    var canSwitchChats: Bool { !isBusy && pendingAsk == nil && pendingPause == nil }

    struct PendingRequest: Equatable {
        let index: Int
        let prompt: String
        /// Files sent with it, for the request card to show while it runs.
        var attachments: [AttachmentRef] = []
    }

    /// The request in flight, or the one paused on a question after a relaunch.
    var activeRequest: PendingRequest? {
        pending ?? chat.thread?.pendingRequest.map { PendingRequest(index: $0.index, prompt: $0.prompt) }
    }

    var outcomeSummary: AgentOutcomeSummary? {
        chat.currentRunner?.outcome.map { AgentOutcomeSummary($0, caps: caps) }
    }

    weak var editor: (any AgentEditorHooks)?

    struct Dependencies {
        let makeBackend: @MainActor (_ key: String, _ model: AgentModel) -> any AgentBackend
        let builder: any AgentBuilding
        let isKnownSymbol: @Sendable (String) -> Bool
        let store: ProjectStore
        let runsRoot: URL
        /// The key for a provider, read once per request and never kept. Nil when the provider can't be used (no key;
        /// a custom endpoint that isn't configured). A keyless custom endpoint gets "".
        let loadKey: @MainActor (ModelProvider) -> String?
        /// The model the user picked in Settings. It only applies to a new thread; nil before any is known.
        let selectedModel: @MainActor () -> AgentModel?
        /// A thread's provider and model ID as a model: its window, prices and image support.
        let resolveModel: @MainActor (ModelProvider, String) -> AgentModel
        let launch: @MainActor () async -> Void
        let setIdleTimerDisabled: @MainActor (Bool) -> Void
        /// The handler behind `run` and the final check, given this chat's builder and the current run folder.
        var makeAppRunner: (@MainActor (_ builder: any AgentBuilding, _ runFolder: @escaping @MainActor () -> URL?) -> AgentRunHandler?)?
        var reference: AgentReference?
        /// Fetches `download_asset` files. Nil where downloads aren't offered.
        var assets: (any AssetDownloading)?
        /// The agent's own web access. Nil where it isn't offered.
        var web: AgentWeb?
        /// Where Swift packages come from, for `add_package`. Nil where packages aren't offered.
        var packages: PackageSetup?
        /// Whether a Brave Search key exists when a chat starts; only then does the new thread offer `web_search`.
        var hasSearchKey: @Sendable () -> Bool = { false }
        /// Whether the iOS SDK is installed when a chat starts; without it the new thread has no build or run tools.
        var isBuildAvailable: @Sendable (_ projectSDK: String) -> Bool = { _ in true }
        /// The minimum iOS the project builds for right now (this iPhone's, capped at the SDK); nil where it isn't known.
        var minimumOS: @Sendable (_ projectSDK: String) -> String? = { _ in nil }
        /// Background running: the continued-processing task, Live Activity and notifications. Nil where a request
        /// never leaves the foreground (screenshots, the eval).
        var background: BackgroundServices?
        var clock: () -> Date = Date.init
        var caps = AgentRunner.Caps()
        /// Titles a chat after its first request: the on-device model when there is one, else the prompt's first line.
        var titleGenerator = ChatTitleGenerator(model: nil)
        /// Keeps two requests that start in the same second from sharing a run folder.
        var makeRunSuffix: () -> String = { String(UUID().uuidString.prefix(6)).lowercased() }
    }

    /// The editor couldn't save its unsaved edits, so the request was not sent.
    struct FlushFailed: LocalizedError {
        var errorDescription: String? {
            "Your unsaved edits couldn't be saved, so the request wasn't sent. Fix the problem shown in the editor and try again."
        }
    }

    @ObservationIgnored let deps: Dependencies
    /// Where this chat's screenshots are stored, for the feed's thumbnails.
    var screenshotStore: any ScreenshotStore { RunsScreenshotStore(root: deps.runsRoot) }
    @ObservationIgnored private let caps: AgentRunner.Caps
    @ObservationIgnored private let sink: ChatSink
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var recorder: AgentRunRecorder?
    @ObservationIgnored private var flushedCount = 0
    @ObservationIgnored private var pendingEvents: [String] = []
    /// The finished runner of the previous request, so its log isn't mistaken for the new one's.
    @ObservationIgnored private weak var previousRunner: AgentRunner?
    @ObservationIgnored private var isTrackingLog = false
    /// The last seen phase was `.runningApp`, so its progress line is written once per run.
    @ObservationIgnored private var wroteRunningApp = false
    @ObservationIgnored private var isTrackingAsk = false
    @ObservationIgnored private let coordinator: AgentBackgroundCoordinator?
    @ObservationIgnored private let lifecycleObservation: AnyObject?
    @ObservationIgnored private let requestAgentSheet: (@MainActor (UUID) -> Void)?
    @ObservationIgnored private let withdrawAgentSheet: (@MainActor (UUID) -> Void)?
    /// Identifies the request in flight. An observation callback registered for an earlier request does nothing, so
    /// it can't re-arm itself or touch the next request's state.
    @ObservationIgnored private var requestToken = UUID()
    /// The runner the coordinator already follows, so it is handed over once per request.
    @ObservationIgnored private weak var followedRunner: AgentRunner?
    @ObservationIgnored private var isTrackingPause = false
    @ObservationIgnored private var isSheetVisible = false
    /// Chats whose title is being generated, so a chat is titled once.
    @ObservationIgnored private var titling: Set<UUID> = []
    /// The first request's record, so its `agent.json` can take the title when the model's lands.
    @ObservationIgnored private var firstRequestRecord: (folder: URL, record: AgentRunRecord)?

    init(project: Project, dependencies: Dependencies) {
        projectID = project.id
        projectName = project.name
        deps = dependencies
        caps = dependencies.caps
        let sink = ChatSink()
        let appRunner = dependencies.makeAppRunner?(dependencies.builder, { [weak sink] in sink?.runFolder })
        let coordinator = dependencies.background.map { Self.makeCoordinator(project, $0, caps: dependencies.caps, sink: sink) }
        self.coordinator = coordinator
        requestAgentSheet = dependencies.background?.requestAgentSheet
        withdrawAgentSheet = dependencies.background?.withdrawAgentSheet
        chat = AgentChat(
            store: dependencies.store, projectID: project.id, builder: dependencies.builder,
            isKnownSymbol: dependencies.isKnownSymbol,
            backend: { model in
                // The thread's provider and model are fixed; a removed key fails the request as a missing key.
                dependencies.makeBackend(dependencies.loadKey(model.provider) ?? "", model)
            },
            resolveModel: dependencies.resolveModel,
            clock: dependencies.clock, caps: dependencies.caps, onDelta: { sink.receive?($0) },
            prepare: { try sink.prepare?() }, runApp: appRunner, reference: dependencies.reference,
            foregroundGate: coordinator, assets: dependencies.assets, web: dependencies.web,
            packages: dependencies.packages?.manager(projectDirectory: dependencies.store.directory(project.id)),
            prefix: { [hasSearchKey = dependencies.hasSearchKey, isBuildAvailable = dependencies.isBuildAvailable,
                       minimumOS = dependencies.minimumOS, store = dependencies.store, id = project.id] in
                let settings = (try? store.load(id).build) ?? .default
                return .current(webSearch: hasSearchKey(), buildAvailable: isBuildAvailable(settings.sdkVersion),
                                build: .init(minOS: minimumOS(settings.sdkVersion), settings: settings))
            },
            screenshotStore: RunsScreenshotStore(root: dependencies.runsRoot))
        self.sink = sink
        // Nothing shows the agent sheet yet: a request that needs the app open waits until it appears.
        coordinator?.sheetVisibilityChanged(false)
        (dependencies.builder as? AgentBuildAdapter)?.onPhase = { [weak coordinator] in coordinator?.tick() }
        lifecycleObservation = dependencies.background?.observeLifecycle { [weak coordinator] in coordinator?.lifecycleChanged() }
        sink.receive = { [weak self] delta in self?.receive(delta) }
        sink.cancelRequest = { [weak self] reason in
            self?.sendTask?.cancel()
            self?.chat.cancel(reason: reason)
        }
        sink.log = { [weak self] line in self?.pendingEvents.append(line) }
        sink.availabilityChanged = { [weak self] in self?.backgroundAvailability = $0 }
        sink.prepare = { [weak self] in
            // Runs before the files are hashed or snapshotted, so the request sees the user's latest typing.
            if self?.editor?.flush() == false { throw FlushFailed() }
        }
    }

    private static func makeCoordinator(_ project: Project, _ services: BackgroundServices, caps: AgentRunner.Caps,
                                        sink: ChatSink) -> AgentBackgroundCoordinator {
        AgentBackgroundCoordinator(
            projectID: project.id, projectName: project.name, symbol: project.icon.symbol,
            tintHex: AgentActivityMapping.tintHex(project.icon.tint), scheduler: services.scheduler,
            presenter: services.makePresenter(), notifier: services.notifier, lifecycle: services.lifecycle,
            defaults: services.defaults, submissionCounter: services.counter, work: services.work, now: services.now,
            schedule: services.schedule, turnCap: caps.maxTurns,
            cancelRequest: { [weak sink] in sink?.cancelRequest?($0) }, log: { [weak sink] in sink?.log?($0) },
            availabilityChanged: { [weak sink] in sink?.availabilityChanged?($0) })
    }

    /// A session that goes away must not leave a request suspended on a question.
    deinit { sendTask?.cancel() }

    // MARK: Actions

    /// Reads the saved thread. A damaged one sets `unusableReason` instead of being overwritten.
    func load() {
        do { try chat.load() } catch { handle(error) }
        syncAnswerDraft()
        refreshChats()
        titleActiveChatIfNeeded()
    }

    /// Starts a fresh draft when the pending questions are new; keeps the user's choices while they stay the same.
    func syncAnswerDraft() {
        let questions = pendingAsk?.questions ?? []
        if answerDraft.questions != questions { answerDraft = AgentAnswerDraft(questions: questions) }
    }

    /// Starts a request on a task this session owns. Does nothing while one runs or while the thread is unusable;
    /// returns whether it started one, so a caller holding the user's text can hand it back when it didn't.
    @discardableResult
    func send(_ prompt: String, attachments: [AttachmentRef] = []) -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if chat.thread == nil { load() }  // so `pending.index` counts the saved requests
        guard !text.isEmpty, !isBusy, pendingAsk == nil, unusableReason == nil else { return false }
        guard hasKeyForNextRequest else { needsKey = true; return false }
        needsKey = false
        lastError = nil
        recordError = nil
        didUndo = false
        pending = PendingRequest(index: chat.nextRequestIndex, prompt: text, attachments: attachments)
        isRunning = true
        sendTask = Task { [weak self] in await self?.perform(prompt: text, attachments: attachments) }
        return true
    }

    /// The provider the next request goes to: the thread's own once it has one, else the model picked in Settings.
    var nextProvider: ModelProvider? { nextModel?.provider }

    /// The model the next request runs on, so the key check and the request agree (a new chat's own model, even
    /// before its first message, over the Settings pick).
    private var nextModel: ModelRef? { chat.nextRequestModel(selected: deps.selectedModel()) }

    /// Whether that provider can be used now (its key is stored, or the custom endpoint is configured).
    var hasKeyForNextRequest: Bool { nextProvider.flatMap { deps.loadKey($0) } != nil }

    /// Whether this chat's model can still be chosen: the chat is empty (no request yet) and usable, and no request has
    /// been accepted. `isRunning` and `pending` are set by `send` itself, before the chat reports a request started.
    var canPickModel: Bool { unusableReason == nil && !isBusy && pending == nil && chat.canPickModel }

    /// Chooses the model for this chat only; the Settings default stays as it is. Refused once the chat has a request.
    func pickModel(_ model: AgentModel) {
        guard canPickModel else { return }
        do { try chat.pickModel(ModelRef(provider: model.provider, id: model.id)) } catch {
            handle(error)
            return
        }
        needsKey = false
        lastError = nil
    }

    /// Continues the request a relaunch found cut short, from its saved messages, without asking for the prompt again.
    func continueInterrupted() {
        guard !isBusy, pendingAsk == nil, unusableReason == nil, let cut = chat.interrupted else { return }
        guard hasKeyForNextRequest else { needsKey = true; return }
        needsKey = false
        lastError = nil
        recordError = nil
        didUndo = false
        pending = PendingRequest(index: cut.index, prompt: cut.prompt)
        isRunning = true
        sendTask = Task { [weak self] in await self?.perform(skippingLog: 0) { try await $0.chat.continueInterrupted() } }
    }

    /// The failed request Retry would resume: the latest one, with nothing running, asking or paused (the same rule as
    /// sending) and a usable thread.
    var retryableRequest: AgentFailedRequest? { isBusy || unusableReason != nil ? nil : chat.retryableRequest }

    /// Resumes the latest request after an API error from where it stopped; the card returns to its running state.
    func retry() {
        guard let failed = retryableRequest else { return }
        guard hasKeyForNextRequest else { needsKey = true; return }
        needsKey = false
        lastError = nil
        recordError = nil
        didUndo = false
        reviewErrors[failed.index] = nil
        let attachments = chat.thread?.requests.last?.attachments ?? []
        pending = PendingRequest(index: failed.index, prompt: failed.prompt, attachments: attachments)
        isRunning = true
        let alreadyLogged = failed.progress.log.count
        sendTask = Task { [weak self] in await self?.perform(skippingLog: alreadyLogged) { try await $0.chat.retryFailed() } }
    }

    /// Answers the agent's questions. While its request is live this resumes it; after a relaunch it continues the
    /// paused request in a new run, which launches the build like any other. Ignored with no question pending.
    func answer(_ answers: [AgentAnswer]) {
        guard pendingAsk != nil, unusableReason == nil else { return }
        if isRunning {
            Task { [weak self] in
                guard let self else { return }
                do { _ = try await chat.answer(answers) } catch { handle(error) }
            }
            return
        }
        guard let paused = chat.thread?.pendingRequest else { return }
        lastError = nil
        recordError = nil
        didUndo = false
        pending = PendingRequest(index: paused.index, prompt: paused.prompt)
        isRunning = true
        let alreadyLogged = paused.progress.log.count
        sendTask = Task { [weak self] in await self?.perform(skippingLog: alreadyLogged) { try await $0.chat.answer(answers) } }
    }

    /// Continues a request that was waiting to run the app when the app was killed. Ignored with nothing paused.
    func resumePaused() {
        guard !isBusy, pendingPause != nil, unusableReason == nil, let paused = chat.thread?.pendingRequest else { return }
        lastError = nil
        recordError = nil
        didUndo = false
        pending = PendingRequest(index: paused.index, prompt: paused.prompt)
        isRunning = true
        let alreadyLogged = paused.progress.log.count
        sendTask = Task { [weak self] in await self?.perform(skippingLog: alreadyLogged) { try await $0.chat.resumePaused() } }
    }

    /// Stops the request: cancels the owned task (which reaches the model call and any request still setting up)
    /// and the running chat. The only way a request ends early. With a question waiting after a relaunch there is
    /// no run to stop, so the question is closed and the request recorded as cancelled.
    func cancel() {
        sendTask?.cancel()
        reviewTask?.cancel()
        chat.cancel()
    }

    /// The project is being deleted: stop the run and drop the chat without writing anything into its folder.
    func discard() {
        sendTask?.cancel()
        reviewTask?.cancel()
        chat.discard()
    }

    /// Restores the files from before the last request. Ignored while a request runs.
    func undo() {
        guard !isBusy, pendingAsk == nil else { return }
        // Undo restores files from disk, so unsaved typing must reach disk first or it would be silently lost.
        if editor?.flush() == false {
            lastError = "Your unsaved edits couldn't be saved, so nothing was undone. Fix the problem shown in the editor and try again."
            return
        }
        do {
            try chat.undo()
            pruneReviewErrors()
            lastError = nil
            didUndo = true
        } catch {
            handle(error)
        }
        editor?.reload()
    }

    // MARK: Checkpoints

    /// Every checkpoint of the project, newest first.
    func checkpoints() -> [Checkpoint] { chat.checkpoints() }

    /// How many files differ between the project now and `checkpoint`; nil when it can't be read.
    func diffCount(of checkpoint: Checkpoint) -> Int? { try? chat.checkpointDiffCount(id: checkpoint.id) }

    /// Saves the project as it is now. Unsaved typing reaches disk first so the checkpoint includes it.
    @discardableResult
    func saveCheckpoint(name: String) -> Bool {
        guard !isBusy, pendingAsk == nil else { return false }
        if editor?.flush() == false {
            lastError = "Your unsaved edits couldn't be saved, so no checkpoint was made. Fix the problem shown in the editor and try again."
            return false
        }
        do {
            try chat.saveCheckpoint(name: name)
            lastError = nil
            return true
        } catch {
            handle(error)
            return false
        }
    }

    /// Deletes a manual checkpoint.
    func deleteCheckpoint(_ checkpoint: Checkpoint) {
        guard !isBusy else { return }
        do { try chat.deleteCheckpoint(id: checkpoint.id) } catch { handle(error) }
    }

    /// Puts the project back to `checkpoint`, after saving the current state as a before-restore checkpoint.
    @discardableResult
    func restore(_ checkpoint: Checkpoint) -> Bool {
        guard !isBusy, pendingAsk == nil else { return false }
        // Like Undo, a restore rewrites files from disk, so unsaved typing must reach disk first.
        if editor?.flush() == false {
            lastError = "Your unsaved edits couldn't be saved, so nothing was restored. Fix the problem shown in the editor and try again."
            return false
        }
        defer { editor?.reload() }
        do {
            let restored = try chat.restoreCheckpoint(id: checkpoint.id)
            if restored { lastError = nil }
            return restored
        } catch {
            handle(error)
            return false
        }
    }

    /// Keeps the current chat in the chat list (unless it is empty) and starts a fresh one on the model chosen in
    /// Settings. If the chat can't be kept, it stays as it is and `lastError` says why.
    func newChat() {
        guard !isBusy else { return }
        guard let model = deps.selectedModel() else { needsKey = true; return }
        do { try chat.newChat(model: model.id, provider: model.provider) } catch {
            lastError = error.localizedDescription
            refreshChats()
            return
        }
        lastError = nil
        resetTransientState()
        refreshChats()
    }

    /// Makes an archived chat the current one, keeping the current chat in the list. Ignored while a request runs or
    /// waits. A chat that can't be read still becomes current, with the usual "start a new chat" notice.
    func reopen(_ id: UUID) {
        guard canSwitchChats else { return }
        resetTransientState()
        do { try chat.reopen(id: id); lastError = nil } catch { handle(error) }
        syncAnswerDraft()
        refreshChats()
        titleActiveChatIfNeeded()
    }

    /// Removes an archived chat and its undo history. The current chat can't be deleted from the list.
    func deleteChat(_ id: UUID) {
        guard canSwitchChats else { return }
        do { try chat.deleteArchived(id: id); lastError = nil } catch { lastError = error.localizedDescription }
        refreshChats()
    }

    /// A user's title for a chat, current or archived. It is never replaced by a generated one.
    func renameChat(_ id: UUID, _ title: String) {
        do { try chat.rename(id: id, title: title) } catch { lastError = error.localizedDescription }
        refreshChats()
        patchFirstRequestRecord(for: id)
    }

    func refreshChats() { archivedChats = chat.archivedChats() }

    /// What a different chat must not inherit from this one: the error, the draft stream, the notices.
    private func resetTransientState() {
        unusableReason = nil
        unusableDetail = nil
        needsKey = false
        didUndo = false
        pending = nil
        stream = AgentStreamText()
        previousRunner = nil
        reviewErrors = [:]
    }

    /// Review errors belong to a request of the current thread; drop those whose request no longer exists (undo).
    private func pruneReviewErrors() {
        let existing = Set(chat.thread?.requests.map(\.index) ?? [])
        reviewErrors = reviewErrors.filter { existing.contains($0.key) }
    }

    /// The chat sheet reports whether it is on screen. A request that needs the app open (to run it) waits for this.
    func sheetVisibilityChanged(_ isVisible: Bool) {
        isSheetVisible = isVisible
        coordinator?.sheetVisibilityChanged(isVisible)
    }

    // MARK: Request

    private func perform(prompt: String, attachments: [AttachmentRef]) async {
        await perform(skippingLog: 0) { session in
            // The same model `hasKeyForNextRequest` checked the key for.
            let model = session.nextModel
            return try await session.chat.send(prompt, attachments: attachments, model: model?.id ?? "",
                                               provider: model?.provider ?? .anthropic)
        }
    }

    /// Runs a request (or the rest of one) through `body`, writing its run files. `skippingLog` is how many log
    /// entries an earlier run of the same request already wrote, so a resumed request doesn't repeat them.
    private func perform(skippingLog: Int, _ body: (AgentChatSession) async throws -> AgentRequestSummary?) async {
        guard !Task.isCancelled else { finish(); return }
        deps.setIdleTimerDisabled(true)
        stream = AgentStreamText()
        flushedCount = skippingLog
        pendingEvents = []
        previousRunner = chat.currentRunner
        recorder = AgentRunRecorder(folder: deps.runsRoot.appendingPathComponent(
            AgentRunFiles.folderName(startedAt: deps.clock(), projectName: projectName, unique: deps.makeRunSuffix())))
        sink.runFolder = recorder?.folder
        (deps.builder as? any AgentLaunchBuilding)?.beginRequest()
        requestToken = UUID()
        isTrackingLog = true
        isTrackingAsk = true
        followedRunner = nil
        observeLog(requestToken)
        observeAsk(requestToken)
        observePause(requestToken)
        await coordinator?.requestStarted()
        do {
            if let summary = try await body(self) { await complete(summary) } else { finishReturningSteer() }
        } catch {
            isTrackingLog = false
            handle(error)
            finishReturningSteer()
        }
    }

    private func complete(_ summary: AgentRequestSummary) async {
        isTrackingLog = false
        logChanged()
        if let runner = activeRunner {
            writeProgress(phase: "finished: \(summary.outcome)", runner: runner)
            let record = runner.makeRecord(threadRequest: summary.index, chatID: chat.chatID,
                                           chatTitle: chat.activeMeta?.title ?? ChatTitle.fallback(prompt: summary.prompt))
            do { try recorder?.write(record) } catch {
                recordError = "Couldn't save agent.json: \(error.localizedDescription)"
            }
            if summary.index == 0, let folder = recorder?.folder { firstRequestRecord = (folder, record) }
        }
        if summary.index == 0 { titleActiveChatIfNeeded() }
        // The runner's final check may already have left the app open: launching again would be a second launch.
        let launches = activeRunner?.endLaunch == .needed
        let steer = takeUndeliveredSteer()
        finish()
        if launches { await launchBuild() }
        apply(steer)
    }

    /// Launches the build this request made. A builder that can't target one build falls back to the app-wide latest.
    private func launchBuild() async {
        guard let builder = deps.builder as? any AgentLaunchBuilding else { return await deps.launch() }
        if await !builder.launchRequestBuild() {
            lastError = "The app built, but couldn't be launched: another build was running. Use Build & Run."
        }
    }

    func finish() {
        // A request that never got a runner (a failed flush, a cancel before the run) still ends its activity.
        if followedRunner == nil { coordinator?.requestAbandoned() }
        isTrackingAsk = false
        isTrackingPause = false
        withdrawAgentSheet?(projectID)
        editor?.reload()
        deps.setIdleTimerDisabled(false)
        pending = nil
        isRunning = false
    }

    /// Request failures that happen before the run: a damaged thread needs New chat, anything else is a notice.
    private func handle(_ error: any Error) {
        switch error {
        case is AgentThreadError, AgentChatError.snapshotCounterExhausted:
            unusableReason = error.localizedDescription
            unusableDetail = (error as? AgentThreadError)?.diagnosticDetail ?? String(describing: error)
        case AgentChatError.busy, AgentChatError.awaitingAnswer, AgentChatError.noPendingQuestion,
             AgentChatError.noPausedRequest, AgentChatError.noInterruptedRequest, AgentChatError.noFailedRequest,
             is CancellationError: break
        default: lastError = error.localizedDescription
        }
    }

    // MARK: Titles

    /// Titles the current chat once it has a first request and no title. The task holds the chat's id, not the chat,
    /// so the title lands wherever the chat is by then (New Chat may archive it while the model works).
    private func titleActiveChatIfNeeded() {
        guard let thread = chat.thread, let first = thread.requests.first,
              let meta = chat.ensureMeta(), meta.title == nil || meta.titleSource == .prompt,
              titling.insert(meta.id).inserted else { return }
        let id = meta.id, prompt = first.prompt, summary = ChatTitle.summaryText(of: thread)
        let generator = deps.titleGenerator
        Task { [weak self] in
            let (title, source) = await generator.title(prompt: prompt, summary: summary)
            self?.titleLanded(id: id, title: title, source: source)
        }
    }

    private func titleLanded(id: UUID, title: String, source: TitleSource) {
        titling.remove(id)
        do { try chat.setTitle(chatID: id, title: title, source: source) } catch {
            lastError = error.localizedDescription
        }
        refreshChats()
        patchFirstRequestRecord(for: id)
    }

    /// Rewrites the first request's `agent.json` with the chat's current title, if that request belongs to chat `id`.
    private func patchFirstRequestRecord(for id: UUID) {
        guard let held = firstRequestRecord, held.record.chatID == id,
              let title = chats.first(where: { $0.id == id })?.meta.title, title != held.record.chatTitle else { return }
        let updated = held.record.settingChat(id: id, title: title)
        do { try AgentRunRecorder(folder: held.folder).write(updated); firstRequestRecord = (held.folder, updated) } catch {
            recordError = "Couldn't save agent.json: \(error.localizedDescription)"
        }
    }

    // MARK: Run files and streaming

    var activeRunner: AgentRunner? {
        guard let runner = chat.currentRunner, runner !== previousRunner else { return nil }
        return runner
    }

    private func receive(_ delta: AgentDelta) {
        if case .toolStart = delta { liveBaselineCache = nil }  // the last write may have changed the file
        stream = stream.applying(delta, turn: chat.currentRunner?.turns ?? 0)
        guard let write = stream.liveWrite, write.countsLines, let name = write.name else { return }
        stream = stream.withLiveChange(LiveWriteChange.compute(old: liveBaseline(for: name), typed: write.contents,
                                                               isFinal: write.isFinal))
    }

    /// The file a live write will replace, read once per file name and kept for the rest of the write.
    private func liveBaseline(for name: String) -> String? {
        if let cached = liveBaselineCache, cached.name == name { return cached.contents }
        let contents = try? deps.store.read(file: name, in: projectID)
        liveBaselineCache = (name, contents)
        return contents
    }
    @ObservationIgnored private var liveBaselineCache: (name: String, contents: String?)?

    /// Re-registers after every change: `withObservationTracking` fires once per registration.
    private func observeLog(_ token: UUID) {
        withObservationTracking { _ = chat.currentRunner?.log.count; _ = chat.currentRunner?.phase } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, token == requestToken, isTrackingLog else { return }
                logChanged()
                observeLog(token)
            }
        }
    }

    /// The screen may lock while the agent waits for answers or for the user to open the app on the sheet, which can
    /// take hours: release the idle-timer lock then, and take it back once the wait is over. Re-registers after every change, like `observeLog`.
    private func observeAsk(_ token: UUID) {
        withObservationTracking { _ = chat.pendingAsk; _ = chat.pausedFor } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, token == requestToken, isTrackingAsk else { return }
                deps.setIdleTimerDisabled(chat.pendingAsk == nil && chat.pausedFor == nil)
                observeAsk(token)
            }
        }
    }

    /// A request waiting for the user to look at the app, while the app is open but the sheet isn't showing: ask the
    /// project screen to bring the sheet up. Re-registers after every change, like `observeLog`.
    private func observePause(_ token: UUID) {
        isTrackingPause = true
        withObservationTracking { _ = chat.pausedFor } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, token == requestToken, isTrackingPause else { return }
                if chat.pausedFor == nil { withdrawAgentSheet?(projectID) } else if !isSheetVisible { requestAgentSheet?(projectID) }
                observePause(token)
            }
        }
    }

    /// Writes one progress line per turn that has come back, and reloads the editor after file writes.
    private func logChanged() {
        guard let runner = activeRunner else { return }
        if followedRunner !== runner {
            followedRunner = runner
            coordinator?.observe(runner)
        }
        noteRunningPhase(of: runner)
        let log = runner.log
        // Runs on phase changes too, so a pause that logs nothing yet still ends the live write card.
        stream = stream.settling(afterLog: log[min(flushedCount, log.count)...], phase: runner.phase)
        guard flushedCount < log.count else { return }
        var wroteFiles = false
        for entry in log[flushedCount...] {
            pendingEvents.append(AgentProgressLine.event(entry.kind))
            switch entry.kind {
            case .turnUsage(let turn, _, _): writeProgress(phase: "turn \(turn)", runner: runner)
            case .fileWritten: wroteFiles = true
            case .fileDeleted: wroteFiles = true
            case .askedQuestions: writeProgress(phase: "asking", runner: runner)
            default: break
            }
        }
        flushedCount = log.count
        if wroteFiles { editor?.reload() }
    }

    /// One "running app" line when the app starts running (the run can last many seconds), not after it ends.
    private func noteRunningPhase(of runner: AgentRunner) {
        let isRunning: Bool = if case .runningApp = runner.phase { true } else { false }
        if isRunning && !wroteRunningApp { writeProgress(phase: "running app", runner: runner) }
        wroteRunningApp = isRunning
    }

    private func writeProgress(phase: String, runner: AgentRunner) {
        // Accepted risk (as in Stage 4): observation coalesces changes, so totals may already include later turns.
        let line = AgentProgressLine(turn: runner.turns, phase: phase, usage: runner.usage, costUSD: runner.costUSD,
                                     builds: runner.builds, failedBuilds: runner.failedBuilds,
                                     wallTimeSeconds: runner.wallTimeSeconds, events: pendingEvents)
        pendingEvents = []
        do { try recorder?.append(line) } catch {
            recordError = "Couldn't save progress.jsonl: \(error.localizedDescription)"
        }
    }
}

/// Lets the chat's closures reach the session, which doesn't exist yet when the chat is made.
@MainActor
private final class ChatSink {
    var receive: (@MainActor (AgentDelta) -> Void)?
    var prepare: (@MainActor () throws -> Void)?
    /// The current request's run folder, for the app check's launch records.
    var runFolder: URL?
    /// The coordinator's way to stop the request (a background expiry) and to note things in the progress log.
    var cancelRequest: (@MainActor (AgentCancelReason) -> Void)?
    var log: (@MainActor (String) -> Void)?
    /// The coordinator found out whether this install can run requests in the background.
    var availabilityChanged: (@MainActor (BackgroundAvailability) -> Void)?
}

/// One `AgentChatSession` per project, owned by the environment so the chat outlives any view. Observable, so the
/// app-wide accessory follows sessions as they start and finish requests.
@MainActor @Observable
final class AgentChatRegistry {
    private var sessions: [UUID: AgentChatSession] = [:]
    @ObservationIgnored private let make: @MainActor (Project) -> AgentChatSession

    init(make: @escaping @MainActor (Project) -> AgentChatSession) { self.make = make }

    func session(for project: Project) -> AgentChatSession {
        if let existing = sessions[project.id] { return existing }
        let session = make(project)
        sessions[project.id] = session
        return session
    }

    /// A request is in flight for this project. Never creates a session.
    func isRunning(projectID: UUID) -> Bool { sessions[projectID]?.isRunning ?? false }

    /// A request is in flight or waiting on the person (questions, a paused run): the project's files belong to the
    /// agent until it ends. Never creates a session.
    func isBusy(projectID: UUID) -> Bool { sessions[projectID]?.isEditorLocked ?? false }

    /// The request to show app-wide: one in flight or waiting for answers, questions first. Never creates a session.
    var accessoryStatus: AgentAccessoryStatus? {
        AgentAccessoryStatus.prominent(sessions.values.compactMap { session in
            AgentAccessoryStatus(projectID: session.projectID, projectName: session.projectName,
                                 isRunning: session.isRunning, phase: session.chat.currentRunner?.phase,
                                 questionCount: session.pendingAsk?.questions.count ?? 0)
        })
    }

    /// Drops a project's session (after the project is deleted), cancelling any request in flight and writing nothing.
    func discard(projectID: UUID) {
        sessions.removeValue(forKey: projectID)?.discard()
    }
}
