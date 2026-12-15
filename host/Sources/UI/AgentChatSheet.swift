import EditRunKit
import SwiftUI

/// The project's agent chat: every request with its log and outcome, an input field, and New chat / Undo.
/// Presented from the project screen with medium and large detents; the editor stays visible behind it.
extension View {
    /// The system subtitle under the title (iOS 26+); earlier systems show the title alone.
    @ViewBuilder fileprivate func agentSubtitle(_ text: String) -> some View {
        if #available(iOS 26, *) { navigationSubtitle(text) } else { self }
    }

    /// A hard scroll-edge effect at the top (iOS 26+), so text scrolling under the bar stays legible.
    @ViewBuilder func hardTopScrollEdge() -> some View {
        if #available(iOS 26, *) { scrollEdgeEffectStyle(.hard, for: .top) } else { self }
    }
}

struct AgentChatSheet: View {
    @Bindable var session: AgentChatSession
    let env: EditorEnvironment

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(RuntimeServices.self) private var runtime
    @State private var draft = ""
    @State private var attachments = AttachmentComposer.initial()
    @FocusState private var isFieldFocused: Bool
    /// `-ui-demo agent-newchat-confirm` opens with the New Chat confirmation showing.
    @State private var confirmation: Confirmation? = DebugLaunch.contains("agent-newchat-confirm") ? .newChat : nil
    @State private var isShowingSettings = false
    /// No key for the next request: the "Add an API key" sheet, not Settings.
    @State private var isShowingAddKey = false
    /// The model list pushed from the empty chat; a pick applies to this chat only.
    @State private var isPickingModel = DebugLaunch.contains("agent-chat-model-picker")
    /// `-ui-demo agent-chats*` opens with the chat list showing.
    @State private var isShowingChats = DebugLaunch.arguments.contains { $0.hasPrefix("agent-chats") }

    private var chat: AgentChat { session.chat }
    private var isAsking: Bool { session.pendingAsk != nil }
    /// What the chat has cost so far, with the request or review in flight counted live.
    private var costTotal: ChatCostTotal { ChatCostTotal(thread: chat.thread, live: chat.liveCost) }
    private var headerModel: AgentModel? {
        let settings = env.agentSettings
        // The chat's own model (a held pick before its thread exists), else the Settings default.
        return chat.nextRequestModel(selected: settings.model).map { settings.resolve($0.provider, $0.id) }
    }
    /// The empty chat draws its own header so the model name can be a button; the system subtitle can't be tapped.
    private var usesCustomHeader: Bool { dynamicTypeSize.isAccessibilitySize || session.canPickModel }
    private func headerSubtitle(cost: ChatCostTotal) -> String {
        AgentChatPresentation.headerSubtitle(modelName: AgentModelBadge.name(headerModel), provider: headerModel?.provider ?? .anthropic,
                                             contextTokens: chat.thread?.contextTokens ?? 0, cost: cost)
    }
    private var headerSubtitle: String { headerSubtitle(cost: costTotal) }
    /// The header as VoiceOver reads it: the subtitle without its symbols, then the cost in words.
    private var headerAccessibilityLabel: String {
        let base = headerSubtitle(cost: ChatCostTotal(thread: nil))
        return (["Agent", base] + [costTotal.spokenCost]).compactMap { $0 }.joined(separator: ", ")
    }
    private var requests: [AgentRequestSummary] { chat.thread?.requests ?? [] }
    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The request in flight, until its summary lands in the thread.
    private var pending: AgentChatSession.PendingRequest? {
        session.activeRequest.flatMap { requests.count <= $0.index ? $0 : nil }
    }

    var body: some View {
        NavigationStack {
            content
                .environment(\.screenshotStore, session.screenshotStore)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if chat.suggestsNewChat, session.unusableReason == nil {
                        AgentLongChatBanner(tokens: chat.thread?.contextTokens ?? 0) { confirmation = .newChat }
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) { inputBar }
                .overlay(alignment: .top) { checkToast }
                .navigationTitle("Agent")
                .agentSubtitle(usesCustomHeader ? "" : headerSubtitle)
                .navigationDestination(isPresented: $isPickingModel) {
                    ModelPickerView(settings: env.agentSettings, mode: .chat, selected: headerModel, onPick: session.pickModel)
                }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
        .confirmationDialog(confirmation?.title ?? "", isPresented: isConfirming, titleVisibility: .visible,
                            presenting: confirmation) { kind in
            Button(kind.actionTitle, role: .destructive) { perform(kind) }
        } message: { kind in
            Text(kind.message)
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsStack(settings: env.agentSettings)
        }
        .sheet(isPresented: $isShowingChats) {
            NavigationStack { AgentChatList(session: session) }
                .presentationDetents([.medium, .large])
        }
        // Cleared when the sheet closes, so the next keyless send raises it again.
        .sheet(isPresented: $isShowingAddKey, onDismiss: { session.needsKey = false }) {
            // The chat's own model (its thread's, or a held pick) needs its own provider's key.
            AddAPIKeySheet(settings: env.agentSettings, chatProvider: chat.nextRequestModel(selected: nil)?.provider)
        }
        .onChange(of: session.needsKey) { _, needsKey in if needsKey { isShowingAddKey = true } }
        .onAppear {
            session.load()
            if DebugLaunch.contains("agent-chat-model-picked") {  // the screenshot scene
                session.pickModel(env.agentSettings.resolve(.anthropic, DemoModelID.haiku))
            }
            session.sheetVisibilityChanged(true)
        }
        .onChange(of: session.incoming.files, initial: true) { takeIncomingFiles() }
        .onChange(of: attachments.draft) { _, draft in env.scenario?.composerChanged(draft) }
        .onDisappear {
            session.sheetVisibilityChanged(false)
            attachments.discard()
        }
        .onChange(of: session.pendingAsk?.toolUseID) { session.syncAnswerDraft() }
        .onChange(of: session.returnedDraft, initial: true) { takeReturnedDraft() }
    }

    /// Files handed to this chat from outside (the run bar's screenshot) become chips, and the field takes focus so the
    /// user can say what's wrong. Nothing is sent.
    private func takeIncomingFiles() {
        let files = session.incoming.take()
        guard !files.isEmpty else { return }
        Task {
            await attachments.add(files: files)
            files.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }
            isFieldFocused = true
        }
    }

    // MARK: Content

    /// "Check finished" / "Check found a problem" after an agent check that closed the app; it goes by itself.
    private var checkToast: some View {
        let checks = runtime.launcher.agentChecks
        return ZStack {
            if let toast = checks.toast {
                AgentCheckToastView(toast: toast) { checks.dismissToast(toast.id) }
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.35), value: checks.toast)
    }

    @ViewBuilder private var content: some View {
        if let reason = session.unusableReason {
            ContentUnavailableView {
                Label("Can't Continue This Chat", systemImage: "exclamationmark.bubble")
            } description: {
                Text(reason)
            } actions: {
                Button("New Chat") { session.newChat() }.buttonStyle(.borderedProminent)
                if let detail = session.unusableDetail {
                    Button("Copy Details") { UIPasteboard.general.string = detail }.buttonStyle(.bordered)
                }
            }
        } else if requests.isEmpty, pending == nil, chat.interrupted == nil {
            emptyState
        } else {
            AgentChatHistory(session: session, requests: requests, pending: pending, interrupted: chat.interrupted,
                             draft: $session.answerDraft,
                             launch: env.builder.launchStatus, onOpenSettings: { isShowingSettings = true }, onAddKey: { isShowingAddKey = true },
                             onNewChat: { confirmation = .newChat })
        }
    }

    /// Centred when it fits. At accessibility text sizes it always scrolls; the bottom safe-area inset (the composer)
    /// then stops the scrolled content above the composer.
    @ViewBuilder private var emptyState: some View {
        if dynamicTypeSize.isAccessibilitySize {
            ScrollView { emptyIntro }
                .defaultScrollAnchor(DebugLaunch.startsScrolledToBottom ? .bottom : .top)
        } else {
            ViewThatFits(in: .vertical) {
                emptyIntro
                ScrollView { emptyIntro }
            }
        }
    }

    private var emptyIntro: some View {
        ContentUnavailableView {
            Label("Ask for Changes", systemImage: "sparkles")
        } description: {
            Text("The agent reads this project, edits its files, builds it on this iPhone and fixes compile errors. You can undo each request.")
        } actions: {
            if !session.hasKeyForNextRequest {
                Button("Add an API key", systemImage: "key") { isShowingAddKey = true }.buttonStyle(.bordered)
            }
            if session.canPickModel {
                Button { isPickingModel = true } label: { AgentModelBadge(model: headerModel, showsChevron: true) }
                    .accessibilityLabel("Model: \(AgentModelBadge.name(headerModel))")
                    .accessibilityHint("Opens the model list. The choice applies to this chat only.")
            }
        }
    }

    // MARK: Input

    @ViewBuilder private var inputBar: some View {
        if isAsking {
            if session.pendingAsk?.approval == nil { answerBar } else { approvalBar }
        } else if isPausedAfterRelaunch { resumeBar } else { promptBar }
    }

    /// The app was closed while the request waited to run the app: nothing is running until the user continues.
    private var isPausedAfterRelaunch: Bool { session.pendingPause != nil && !session.isRunning }

    private var resumeBar: some View {
        actionBar {
            Button("Stop", role: .cancel, action: session.cancel)
                .chatSecondaryAction()
        } primary: {
            Button {
                session.resumePaused()
            } label: {
                Text("Resume").frame(maxWidth: .infinity)
            }
            .chatPrimaryAction()
        }
        .chatInputChrome()
    }

    /// Secondary and primary buttons side by side; stacked with the primary on top at accessibility text sizes,
    /// where side by side would hyphenate the labels.
    private func actionBar<Secondary: View, Primary: View>(
        @ViewBuilder secondary: () -> Secondary, @ViewBuilder primary: () -> Primary
    ) -> some View {
        let isStacked = dynamicTypeSize.isAccessibilitySize
        let layout = isStacked ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            if isStacked { primary(); secondary() } else { secondary(); primary() }
        }
    }

    /// While the agent asks to use a network domain, the card carries Allow and Don't Allow; the bar only cancels.
    private var approvalBar: some View {
        Button("Cancel Request", role: .cancel, action: session.cancel)
            .chatSecondaryAction()
            .frame(maxWidth: .infinity)
            .chatInputChrome()
    }

    /// While the agent waits for answers, the prompt field gives way to Continue and Cancel.
    private var answerBar: some View {
        actionBar {
            Button("Cancel", role: .cancel, action: session.cancel)
                .chatSecondaryAction()
        } primary: {
            Button {
                session.answer(session.answerDraft.answers)
            } label: {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .chatPrimaryAction()
            .disabled(!session.answerDraft.canContinue)
        }
        .chatInputChrome()
    }

    /// iOS 26+: the field and Send/Stop float together in one glass shape over the history, as in Messages.
    /// Earlier systems keep the opaque bar with a filled field.
    private var promptBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !attachments.isEmpty { AttachmentChips(composer: attachments, floating: true) }
            if !session.supportsAttachments {
                Text("Start a new chat to attach files.")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 8)
            }
            if let note = AgentBackgroundNote.text(for: session.backgroundAvailability) {
                // Capped so a standing note above the composer leaves the transcript room at the largest sizes.
                Text(note)
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 8)
                    .fixedSize(horizontal: false, vertical: true)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
            promptField
        }
        .chatInputChrome()
    }

    private var promptField: some View {
        HStack(alignment: .bottom, spacing: 6) {
            if session.supportsAttachments {
                AttachmentPaperclip(composer: attachments)
                    .disabled(session.isRunning || session.unusableReason != nil)
            }
            TextField(placeholder, text: $draft, axis: .vertical)
                .focused($isFieldFocused)
                .lineLimit(1...5)
                .padding(.vertical, 11)
                .chatFieldFill()
                .disabled(isComposerDisabled)
                .pasteImagesAsAttachments(into: attachments, isEnabled: session.supportsAttachments && !session.isRunning)
                .onSubmit(send)
            if session.isRunning {
                if !trimmedDraft.isEmpty { sendButton }
                Button(action: session.cancel) {
                    Image(systemName: "stop.circle.fill").font(.title).symbolRenderingMode(.hierarchical)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .tint(.red)
                .accessibilityLabel("Cancel")
            } else {
                sendButton
            }
        }
        .chatComposerShape()
    }

    private var sendButton: some View {
        Button(action: send) {
            Image(systemName: "arrow.up.circle.fill").font(.title)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .disabled(isSendDisabled)
        .accessibilityLabel(session.isRunning ? "Add to request" : "Send")
    }

    /// While the agent works the field takes text to add to the request (it queues until the agent's next step); a
    /// review of a finished request keeps it locked.
    private var placeholder: String {
        if session.isReviewing { return "Reviewing…" }
        return session.isRunning ? "Add to this request" : "Ask for a change"
    }
    private var isComposerDisabled: Bool { session.isReviewing || session.unusableReason != nil }
    private var isSendDisabled: Bool {
        session.isRunning ? trimmedDraft.isEmpty : !attachments.canSend(text: draft) || session.unusableReason != nil
    }

    private func send() {
        if session.isRunning { return steer() }
        guard attachments.canSend(text: draft), !session.isReviewing else { return }
        guard session.hasKeyForNextRequest else { isShowingAddKey = true; return }
        // A refused send (full project, no key) keeps the text and the chips so nothing the user wrote is lost.
        guard session.send(trimmedDraft, staged: attachments.readyFiles) else { return }
        attachments.sent()
        draft = ""
    }

    /// Queues the text for the running request. A refused one stays in the field.
    private func steer() {
        guard session.steer(trimmedDraft) else { return }
        draft = ""
    }

    /// Steering text a cancelled or failed request handed back lands in the field, ahead of anything typed since.
    private func takeReturnedDraft() {
        guard let text = session.takeReturnedDraft() else { return }
        draft = [text, trimmedDraft].filter { !$0.isEmpty }.joined(separator: "\n\n")
        isFieldFocused = true
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { SheetCloseButton() }
        // At accessibility sizes the system title and subtitle outgrow the bar and collide with the grabber, so the
        // header is drawn at a capped size, as system navigation bars cap their titles. An empty chat draws it too,
        // so the model name can be tapped.
        if usesCustomHeader {
            ToolbarItem(placement: .principal) { customHeader }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu("More", systemImage: "ellipsis") {
                Button("Chats", systemImage: "bubble.left.and.text.bubble.right") { isShowingChats = true }
                Button("New Chat", systemImage: "square.and.pencil") { confirmation = .newChat }
                Button("Undo Agent Changes", systemImage: "arrow.uturn.backward") { confirmation = .undo }
                    .disabled(!chat.canUndo)
            }
            .disabled(session.isRunning || isAsking)
        }
    }

    @ViewBuilder private var customHeader: some View {
        Group {
            if session.canPickModel { pickableHeader } else { plainHeader }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private var headerSubtitleText: some View { Text(headerSubtitle).font(.caption).multilineTextAlignment(.center) }

    /// Title and subtitle as one element, read with the cost in words.
    private var plainHeader: some View {
        VStack(spacing: 0) {
            Text("Agent").font(.headline)
            // Wraps rather than truncating: the cost is the part at the end.
            headerSubtitleText.foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(headerAccessibilityLabel)
        .accessibilityAddTraits(.isHeader)
    }

    /// An empty chat: the model name is a button into the model list (this chat only).
    private var pickableHeader: some View {
        VStack(spacing: 0) {
            Text("Agent").font(.headline).accessibilityAddTraits(.isHeader)
            Button { isPickingModel = true } label: {
                HStack(spacing: 3) {
                    headerSubtitleText.fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true)
                }
                .font(.caption).foregroundStyle(.tint)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Model: \(AgentModelBadge.name(headerModel))")
            .accessibilityHint("Opens the model list. The choice applies to this chat only.")
        }
    }

    // MARK: Confirmations

    private enum Confirmation: Identifiable {
        case newChat, undo

        var id: Self { self }
        var title: String { self == .newChat ? "Start a New Chat?" : "Undo Agent Changes?" }
        var actionTitle: String { self == .newChat ? "New Chat" : "Undo Changes" }
        var message: String {
            switch self {
            case .newChat:
                "This chat is kept in Chats, so you can reopen it and keep going. Your files stay as they are."
            case .undo:
                "The files go back to how they were before the last request. Edits you made by hand since then, including changes made in other chats, are lost too."
            }
        }
    }

    private func perform(_ kind: Confirmation) {
        switch kind {
        case .newChat: session.newChat()
        case .undo: session.undo()
        }
    }

    private var isConfirming: Binding<Bool> {
        Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })
    }
}

/// Above 150K context tokens: every request resends the whole chat, so suggest starting over.
private struct AgentLongChatBanner: View {
    let tokens: Int
    let onNewChat: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "text.bubble.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text("This chat is getting long").font(.subheadline.weight(.semibold))
                Text("It's \(AgentFormat.tokens(tokens)) tokens, and each request sends all of it again. A new chat is faster and cheaper; your files stay as they are.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("New Chat", action: onNewChat)
                    .font(.footnote.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .tint(.orange)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { Rectangle().fill(.bar).overlay(Color.orange.opacity(0.12)) }
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// The chat's input styling: floating Liquid Glass on iOS 26+, the opaque bar before.
private extension View {
    private static var composerShape: RoundedRectangle { RoundedRectangle(cornerRadius: 24, style: .continuous) }

    /// Where the bar sits: floating with a margin over the history, or full width on the bar material with a divider.
    @ViewBuilder func chatInputChrome() -> some View {
        if #available(iOS 26, *) {
            padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 8)
        } else {
            padding(.horizontal, 16).padding(.vertical, 10)
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
        }
    }

    /// The field and its button share one glass shape; before iOS 26 the field alone gets a fill.
    @ViewBuilder func chatComposerShape() -> some View {
        if #available(iOS 26, *) {
            padding(.leading, 16).padding(.trailing, 4).padding(.vertical, 2)
                .glassEffect(.regular, in: Self.composerShape)
        } else {
            self
        }
    }

    @ViewBuilder func chatFieldFill() -> some View {
        if #available(iOS 26, *) {
            self
        } else {
            padding(.horizontal, 14)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
    }

    @ViewBuilder func chatSecondaryAction() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glass).controlSize(.large)
        } else {
            buttonStyle(.bordered).controlSize(.large)
        }
    }

    @ViewBuilder func chatPrimaryAction() -> some View {
        if #available(iOS 26, *) {
            buttonStyle(.glassProminent).controlSize(.large)
        } else {
            buttonStyle(.borderedProminent).controlSize(.large)
        }
    }
}
