import EditRunKit
import SwiftUI

/// Loads a project by ID for the navigation destination.
struct ProjectScreen: View {
    let id: UUID
    let env: EditorEnvironment
    /// Open with the agent chat sheet presented (New with Agent).
    var presentsAgent = false

    var body: some View {
        if let project = try? env.store.load(id) {
            ProjectView(model: ProjectEditorModel(project: project, store: env.store, builder: env.builder,
                                                  session: env.session),
                        env: env, chat: env.agentChats.session(for: project), presentsAgent: presentsAgent)
        } else {
            ContentUnavailableView("Project Not Found", systemImage: "questionmark.folder",
                                   description: Text("It may have been deleted."))
        }
    }
}

/// The editor screen: file tabs, Runestone editor, inline issues, Run/Stop, and the agent chat.
/// While an agent request runs, the editor is read-only and file changes and Build are disabled.
struct ProjectView: View {
    @State var model: ProjectEditorModel
    let env: EditorEnvironment
    let chat: AgentChatSession

    @State private var isShowingAgent: Bool
    @State private var agentDetent: PresentationDetent = .medium

    @Environment(\.scenePhase) private var scenePhase
    @Environment(RuntimeServices.self) private var runtime
    @Environment(SDKLibrary.self) private var sdk
    @State private var isIssuesExpanded = true
    @State private var isShowingStatus = false
    @State private var isShowingBuildSettings = false
    @State private var crashLog: GuestCrashLogItem?
    @State private var fileNamePrompt: FileNamePrompt?
    @State private var fileNameDraft = ""
    @State private var fileToDelete: String?
    @State private var isShowingAssets = false
    @State private var isShowingNotes = false
    @State private var isShowingCheckpoints = false
    @State private var sourceSharing = SourceSharing()
    @State private var isShowingNetworkAccess = false
    @State private var packages: PackagesModel?
    @State private var isShowingAddToHomeScreen = false
    @State private var isShowingExport = false
    @State private var isShowingSigning = false
    @State private var isShowingNotifications = false

    init(model: ProjectEditorModel, env: EditorEnvironment, chat: AgentChatSession, presentsAgent: Bool = false) {
        _model = State(initialValue: model)
        self.env = env
        self.chat = chat
        _isShowingAgent = State(initialValue: presentsAgent)
    }

    /// A request runs or the agent waits for answers: the editor and file changes stay locked.
    private var isAgentRunning: Bool { chat.isEditorLocked }

    var body: some View {
        sheeted
            .alert(fileNamePrompt?.title ?? "", isPresented: isPromptingFileName, presenting: fileNamePrompt) { prompt in
                TextField("Name.swift", text: $fileNameDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button(prompt.confirmTitle) { commit(prompt) }
                    .disabled(!NameDraft.isSubmittable(fileNameDraft))
            }
            .confirmationDialog("Delete \(fileToDelete ?? "")?", isPresented: isConfirmingDelete,
                                titleVisibility: .visible, presenting: fileToDelete) { file in
                Button("Delete File", role: .destructive) { if !isAgentRunning { model.deleteFile(file) } }
            } message: { _ in
                Text("This can't be undone.")
            }
            .alert("Something Went Wrong", isPresented: isShowingError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .onChange(of: scenePhase) { _, phase in if phase != .active { model.flush() } }
            .onChange(of: env.router.request) { _, request in showAgentIfRequested(request) }
            .onAppear {
                env.builder.flushPendingEdits = { model.flush() }
                chat.editor = model
                chat.load()
                model.refreshAssets()
                showAgentIfRequested(env.router.request)
            }
            .onDisappear {
                model.flush()
                env.builder.flushPendingEdits = nil
            }
            // The setup sheet and the missing-SDK sheet both drive the sign-in sheet: only one may be up.
            .onChange(of: sdk.isPresentingSetup) { _, isPresenting in if isPresenting { model.missingSDK = nil } }
            .task {
                #if DEBUG
                // `-missing-sdk-project <version>` (screenshot scenes): open the sheet Run would, for that SDK version.
                if let version = DebugLaunch.value(after: "-missing-sdk-project") { model.missingSDK = MissingSDKRequest(version: version) }
                #endif
                if let demo = env.scenario?.agentChat { openAgentDemo(demo) }
                if env.scenario?.opensAssets == true { isShowingAssets = true }
                if env.scenario?.opensNetworkAccess == true { showNetworkAccess() }
                if env.scenario?.opensNotes == true { isShowingNotes = true }
                if env.scenario?.opensBuildSettings == true { isShowingBuildSettings = true }
                if env.scenario?.opensCheckpoints == true { isShowingCheckpoints = true }
                if env.scenario?.notificationsDemo != nil { isShowingNotifications = true }
                if env.scenario?.packagesDemo != nil { packages = env.makePackagesModel(for: model) }
                await env.scenario?.drive(model, showStatus: { isShowingStatus = true })
                if env.scenario?.opensCrashLog == true, let report = env.builder.launchCrash {
                    crashLog = GuestCrashLogItem(report: report)
                }
            }
    }

    /// The editor chrome, split from the sheets and dialogs so each part type-checks quickly.
    private var chrome: some View {
        editor
            .safeAreaInset(edge: .top, spacing: 0) { topBar }
            .safeAreaInset(edge: .bottom, spacing: 0) { issues }
            .navigationTitle(model.project.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .toolbarBackground(.visible, for: .navigationBar)
            // A focused workspace, as document editors are: no tab bar over the Issues panel and the last lines of code.
            // Back and the title keep people oriented, and Run reaches the running app.
            .toolbar(.hidden, for: .tabBar)
    }

    private var sheeted: some View {
        chrome
            .sheet(isPresented: $isShowingStatus) {
                BuildStatusView(store: env.store, session: env.session)
            }
            .sheet(isPresented: $isShowingBuildSettings) {
                BuildSettingsView(store: env.store, projectID: model.project.id, minimumOSLabel: env.minimumOSLabel(projectSDK: currentSDKVersion),
                                  isLocked: isAgentRunning, initialFlagDraft: env.scenario?.buildSettingsFlagDraft ?? "")
            }
            .sheet(item: $model.missingSDK) { request in
                MissingSDKSheet(version: request.version, onUseDefault: useDefaultSDK, onInstalled: run)
            }
            .sheet(item: $crashLog) { GuestCrashLogSheet(report: $0.report) }
            .modifier(NotesPresentation(isPresented: $isShowingNotes, notes: ProjectNotes(projectDir: env.store.directory(model.project.id)),
                                        isLocked: isAgentRunning || env.scenario?.locksProjectTools == true))
            .modifier(CheckpointsPresentation(isPresented: $isShowingCheckpoints, session: chat,
                                              isLocked: isAgentRunning || env.scenario?.locksProjectTools == true))
            .sourceSharing(sourceSharing)
            .modifier(AssetsPresentation(isPresented: $isShowingAssets, model: model, isLocked: isAgentRunning))
            .modifier(PackagesPresentation(model: $packages, isLocked: isAgentRunning))
            .modifier(NotificationsPresentation(isPresented: $isShowingNotifications, projectID: model.project.id,
                                                scheduler: env.scenario?.notificationsDemo?.scheduler(projectID: model.project.id)
                                                    ?? runtime.notifications))
            .sheet(isPresented: $isShowingAddToHomeScreen) {
                AddToHomeScreenSheet(app: BuiltApp(id: model.project.id, name: model.project.name, icon: model.project.icon))
                    .presentationDetents([.large])
            }
            .sheet(isPresented: $isShowingExport) {
                ExportToStoreSheet(app: BuiltApp(id: model.project.id, name: model.project.name, icon: model.project.icon),
                              model: ExportModel.make(project: model.project, env: env),
                                  store: env.scenario?.exportStore ?? runtime.installingStore)
                    .presentationDetents([.large])
            }
            .sheet(isPresented: $isShowingSigning) { SettingsSheet(env: env, initialPath: [.signingRuntime]) }
            .sheet(isPresented: $isShowingNetworkAccess) {
                NetworkAccessSheet(domains: model.project.allowedDomains, isLocked: isAgentRunning,
                                   onRemove: model.removeDomain)
                    .presentationDetents([.medium, .large])
            }
            .sheet(isPresented: $isShowingAgent) {
                AgentChatSheet(session: chat, env: env)
                    .presentationDetents([.medium, .large], selection: $agentDetent)
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            .modifier(ExpandsForQuestions(askID: chat.pendingAsk?.toolUseID, isSheetShown: isShowingAgent, detent: $agentDetent))
    }

    /// A link, a notification tap, or a request waiting for the app to be open on the sheet asked for this project's agent.
    private func showAgentIfRequested(_ request: AgentDeepLinkRouter.Request?) {
        guard let request, request.projectID == model.project.id else { return }
        isShowingAgent = true
        env.router.consume(request)
    }

    // MARK: Pieces

    @ViewBuilder private var editor: some View {
        if let file = model.selectedFile {
            CodeEditorView(file: file, text: model.selectedText, highlights: model.highlights[file] ?? [],
                           jump: model.jump, isEditable: !isAgentRunning) { model.textChanged($0, in: file) }
                .ignoresSafeArea(.container, edges: .bottom)
        } else {
            ContentUnavailableView {
                Label("No Files", systemImage: "doc")
            } actions: {
                Button("Add File") { prompt(.add) }.disabled(isAgentRunning)
            }
        }
    }

    private var topBar: some View {
        VStack(spacing: 0) {
            FileListView(files: model.project.fileOrder, selected: model.selectedFile, issueCounts: issueMarkers,
                         assetCount: model.assets.count, onShowAssets: { isShowingAssets = true },
                         onSelect: model.select, onAdd: { prompt(.add) },
                         onRename: { prompt(.rename($0)) },
                         onDelete: { if !isAgentRunning { fileToDelete = $0 } },
                         onMove: { if !isAgentRunning { model.moveFile($0, onto: $1) } })
            BuildProgressBar(phase: model.phase, isBuilding: model.isBuilding)
            PipelineNoticeView(needsRestart: env.builder.needsRestart, notice: env.builder.notice ?? env.runLinks.notice,
                               launch: model.isBuilding || model.lastReport == nil ? .none : env.builder.launchStatus,
                               onImportCertificate: { if !runtime.beginImportFromNotice() { isShowingSigning = true } },
                               store: runtime.installingStore,
                               crash: env.builder.launchCrash, onShowLog: { crashLog = GuestCrashLogItem(report: $0) })
            if !sdk.isBuildAvailable { SDKMissingNotice() }
        }
        .background(.bar)
    }

    @ViewBuilder private var issues: some View {
        if let report = model.lastReport, !report.diagnostics.isEmpty || report.failureMessage != nil {
            DiagnosticsView(diagnostics: report.diagnostics, failureMessage: report.failureMessage,
                            onSelect: model.open, isExpanded: $isIssuesExpanded)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            BuildActivityView(title: model.project.name, isBuilding: model.isBuilding, phase: model.phase,
                              report: model.lastReport, packageProgress: env.builder.packageProgress)
        }
        // Back · title · ⋯ and Agent · Run/Stop: the title never gets pushed out.
        ToolbarItem(placement: .topBarTrailing) {
            Menu("More", systemImage: "ellipsis") {
                if isAppRunning {
                    Section {
                        Button("Show App", systemImage: "iphone.gen3", action: runtime.launcher.show)
                        Button("Run Again", systemImage: "play.fill", action: run).disabled(!canRun)
                    }
                }
                Button("Add to Home Screen", systemImage: "plus.app") { isShowingAddToHomeScreen = true }
                Button(StoreCopy.exportLabel(runtime.installingStore), systemImage: "square.and.arrow.up") { isShowingExport = true }
                    .disabled(!exportAvailability.isEnabled)
                if let reason = exportAvailability.disabledReason { Text(reason) }
                Button("Network Access", systemImage: "globe") { showNetworkAccess() }
                Button("Notifications", systemImage: "bell") { isShowingNotifications = true }
                Button("Notes", systemImage: "note.text") { isShowingNotes = true }
                Button("Checkpoints", systemImage: "clock.arrow.circlepath") { isShowingCheckpoints = true }
                Button("Share Source…", systemImage: "square.and.arrow.up.on.square") {
                    sourceSharing.share(projectID: model.project.id, store: env.store)
                }
                if env.offersPackages { Button("Packages", systemImage: "shippingbox") { packages = env.makePackagesModel(for: model) } }
                Button("Build Settings", systemImage: "slider.horizontal.3") { isShowingBuildSettings = true }
                Button("Build Status", systemImage: "gauge.with.dots.needle.50percent") { isShowingStatus = true }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            AgentToolbarButton(isRunning: chat.isRunning && chat.pendingAsk == nil, isAsking: chat.pendingAsk != nil) { isShowingAgent = true }
        }
        ToolbarItem(placement: .topBarTrailing) {
            RunStopButton(isBuilding: model.isBuilding, isAppRunning: isAppRunning, canRun: canRun,
                          run: run, stop: runtime.launcher.stop)
        }
    }

    private func showNetworkAccess() {
        model.refreshDomains()
        isShowingNetworkAccess = true
    }

    /// Same "is there a build" rule as the run link, so the item is disabled exactly when it would say "Build this app first."
    private var exportAvailability: ExportAvailability {
        let installed = (try? GuestInstaller(root: env.installRoot).installed(bundleId: model.project.bundleID)) != nil
        return ExportAvailability.state(isInstalled: installed, isAgentRunning: isAgentRunning,
                                         isAppRunning: isAppRunning)
    }

    private var isAppRunning: Bool { runtime.launcher.runningProjectID == model.project.id }
    /// Run needs the toolchain and no agent request holding the files.
    /// On a device the missing-SDK prompt is reached through Run, so a missing SDK doesn't disable it.
    private var canRun: Bool {
        env.builder.canBuild && !isAgentRunning && (BuildPaths.target.platform == .device || sdk.isBuildAvailable)
    }

    /// The project's SDK as saved: Build Settings writes the store, not the editor's copy.
    private var currentSDKVersion: String {
        (try? env.store.load(model.project.id).build.sdkVersion) ?? model.project.build.sdkVersion
    }

    /// "Use <default> for this project": writes the default SDK into the project's settings, then runs again.
    private func useDefaultSDK(_ version: String) {
        do {
            let current = try env.store.load(model.project.id).build
            try env.store.setBuildSettings(model.project.id, MissingSDKPrompt.apply(.useDefault(version), to: current))
        } catch {
            model.errorMessage = error.localizedDescription
            return
        }
        run()
    }

    private func run() {
        isIssuesExpanded = true
        Task { await model.build() }
    }

    // MARK: File name prompts

    private enum FileNamePrompt: Identifiable {
        case add
        case rename(String)

        var id: String { if case .rename(let f) = self { "rename-\(f)" } else { "add" } }
        var title: String { if case .rename = self { "Rename File" } else { "New File" } }
        var confirmTitle: String { if case .rename = self { "Rename" } else { "Add" } }
    }

    private func prompt(_ kind: FileNamePrompt) {
        guard !isAgentRunning else { return }
        if case .rename(let file) = kind { fileNameDraft = file } else { fileNameDraft = "" }
        fileNamePrompt = kind
    }

    private func commit(_ prompt: FileNamePrompt) {
        guard !isAgentRunning else { return }
        switch prompt {
        case .add: model.addFile(named: fileNameDraft)
        case .rename(let old): model.renameFile(old, to: fileNameDraft)
        }
    }

    /// Screenshot scenes: open the chat sheet, at the large detent if asked, and send a prompt.
    private func openAgentDemo(_ demo: AgentChatDemo) {
        agentDetent = demo.large ? .large : .medium
        isShowingAgent = true
        if let prompt = demo.prompt { chat.send(prompt) }
        if !demo.steers.isEmpty { Task { await chat.steerWhenRunning(demo.steers, fromTurn: demo.steersFromTurn) } }
        if demo.presetsAnswers {
            chat.load()
            chat.answerDraft = AgentChatDemo.exampleDraft()
        }
    }

    private var isPromptingFileName: Binding<Bool> {
        Binding(get: { fileNamePrompt != nil }, set: { if !$0 { fileNamePrompt = nil } })
    }

    private var isConfirmingDelete: Binding<Bool> {
        Binding(get: { fileToDelete != nil }, set: { if !$0 { fileToDelete = nil } })
    }

    private var isShowingError: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
    }

    /// Worst severity per file, for the dot on each tab.
    private var issueMarkers: [String: Diagnostic.Severity] {
        model.diagnostics.reduce(into: [:]) { result, d in
            guard let file = d.file else { return }
            if result[file] != .error { result[file] = d.severity }
        }
    }
}

/// The Assets sheet, and a refresh of the list when an agent request finishes (it writes `Assets/` behind the model's back).
private struct AssetsPresentation: ViewModifier {
    @Binding var isPresented: Bool
    let model: ProjectEditorModel
    let isLocked: Bool
    /// `-ui-demo assets-attachments` opens tall, so both sections show.
    @State private var detent: PresentationDetent = DebugLaunch.containsAny(of: ["assets-attachments", "assets-expanded"]) ? .large : .medium

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) {
                AssetsSheet(assets: model.assets, folders: model.assetFolders, directory: model.assetDirectory,
                            attachments: model.attachments, attachmentDirectory: model.attachmentDirectory,
                            isLocked: isLocked, onDelete: model.deleteAsset, onDeleteAttachment: model.deleteAttachment,
                            onAdd: model.importAssets,
                            folderActions: AssetFolderActions(create: model.createAssetFolder, move: model.moveAsset,
                                                              rename: model.renameAsset, deleteFolder: model.deleteAssetFolder))
                    .presentationDetents([.medium, .large], selection: $detent)
            }
            .onChange(of: isLocked) { _, locked in if !locked { model.refreshAssets() } }
    }
}

/// The Notes sheet. Its own modifier keeps the editor's `body` quick to type-check.
private struct NotesPresentation: ViewModifier {
    @Binding var isPresented: Bool
    let notes: ProjectNotes
    let isLocked: Bool

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            ProjectNotesSheet(notes: notes, isLocked: isLocked)
                .presentationDetents([.medium, .large])
        }
    }
}

/// The Notifications sheet (P-12). Its own modifier keeps the editor's `body` quick to type-check.
private struct NotificationsPresentation: ViewModifier {
    @Binding var isPresented: Bool
    let projectID: UUID
    let scheduler: GuestNotificationScheduler?

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            GuestNotificationsSheet(projectID: projectID, scheduler: scheduler)
                .presentationDetents([.medium, .large])
        }
    }
}

/// The Checkpoints sheet. Its own modifier keeps the editor's `body` quick to type-check.
private struct CheckpointsPresentation: ViewModifier {
    @Binding var isPresented: Bool
    let session: AgentChatSession
    let isLocked: Bool

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            CheckpointsSheet(session: session, isLocked: isLocked)
                .presentationDetents([.medium, .large])
        }
    }
}

/// The Packages sheet, shown while `model` is set, and a refresh of its list when an agent request finishes (adding or
/// removing a package changes the pins behind the model's back).
private struct PackagesPresentation: ViewModifier {
    @Binding var model: PackagesModel?
    let isLocked: Bool

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { model != nil }, set: { if !$0 { model = nil } })) {
                if let model {
                    PackagesSheet(model: model, isLocked: isLocked)
                        .presentationDetents([.medium, .large])
                }
            }
            .onChange(of: isLocked) { _, locked in if !locked { Task { await model?.refresh() } } }
    }
}

/// Toolbar title with a live build status line underneath, like Xcode's activity view.
struct BuildActivityView: View {
    let title: String
    let isBuilding: Bool
    let phase: BuildPhase?
    let report: BuildReport?
    var packageProgress: PackageBuildProgress?

    var body: some View {
        VStack(spacing: 1) {
            Text(title).font(.headline).lineLimit(1)
            HStack(spacing: 4) {
                status
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .contentTransition(.opacity)
        }
        .animation(.default, value: phase)
        .animation(.default, value: isBuilding)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var status: some View {
        if isBuilding {
            if let packageProgress, phase == .frontend {
                Text("Compiling \(packageProgress.package) (\(packageProgress.index) of \(packageProgress.total))…")
            } else if let phase {
                Text("\(phase.title)… \(phase.step) of \(BuildPhase.allCases.count)")
            } else {
                Text("Saving…")
            }
        } else if let report {
            ResultIcon(succeeded: report.succeeded).imageScale(.small)
            Text(report.succeeded ? "Build Succeeded · \(report.timings.total) ms" : "Build Failed · \(report.summary)")
        } else {
            Text("Ready")
        }
    }
}

/// Thin progress line under the file tabs while a build runs.
private struct BuildProgressBar: View {
    let phase: BuildPhase?
    let isBuilding: Bool

    var body: some View {
        GeometryReader { geo in
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: geo.size.width * fraction)
                .animation(.easeInOut(duration: 0.3), value: fraction)
        }
        .frame(height: 2)
        .opacity(isBuilding ? 1 : 0)
        .animation(.easeOut(duration: 0.4), value: isBuilding)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var fraction: CGFloat {
        guard let phase else { return 0.04 }
        return CGFloat(phase.step) / CGFloat(BuildPhase.allCases.count + 1)
    }
}

/// Opens the agent chat. Shows a spinner while a request runs, and a question mark while the agent waits for
/// answers, so a closed sheet still says what the agent needs.
private struct AgentToolbarButton: View {
    let isRunning: Bool
    let isAsking: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if isAsking {
                Label("Agent", systemImage: "questionmark.bubble.fill")
            } else if isRunning {
                ProgressView().controlSize(.small)
            } else {
                Label("Agent", systemImage: "sparkles")
            }
        }
        .accessibilityLabel(isAsking ? "Agent, waiting for your answers" : isRunning ? "Agent, working" : "Agent")
    }
}

/// The primary toolbar action, one control as in Xcode: Run builds and runs; while the project's app runs it turns
/// into Stop. Show App and Run Again are in the ⋯ menu (a context menu doesn't open on a toolbar item).
/// Glass-prominent on iOS 26+, bordered-prominent before.
private struct RunStopButton: View {
    let isBuilding: Bool
    let isAppRunning: Bool
    let canRun: Bool
    let run: () -> Void
    let stop: () -> Void

    var body: some View {
        if #available(iOS 26, *) {
            control.buttonStyle(.glassProminent)
        } else {
            control.buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder private var control: some View {
        if isBuilding {
            Button {} label: { ProgressView().controlSize(.small) }
                .disabled(true)
                .accessibilityLabel("Building")
        } else if isAppRunning {
            Button(action: stop) { Label("Stop", systemImage: "stop.fill") }
                .accessibilityLabel("Stop")
                .accessibilityHint("Stops the app")
        } else {
            Button(action: run) { Label("Run", systemImage: "play.fill") }
                .disabled(!canRun)
                .accessibilityLabel("Run")
                .accessibilityHint("Builds the app and runs it")
        }
    }
}

/// Questions need room: the agent sheet grows to full height when they arrive, or when it opens with some waiting.
/// Never forced back down, so people can still drag it away.
private struct ExpandsForQuestions: ViewModifier {
    let askID: String?
    let isSheetShown: Bool
    @Binding var detent: PresentationDetent

    func body(content: Content) -> some View {
        content
            .onChange(of: askID) { expand() }
            .onChange(of: isSheetShown) { expand() }
    }

    private func expand() {
        guard askID != nil, isSheetShown, detent != .large else { return }
        withAnimation { detent = .large }
    }
}
