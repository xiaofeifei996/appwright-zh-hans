import EditRunKit
import SwiftUI

/// A launch-argument script (`-ui-demo`, `-e2e`) that opens a project and drives the editor
/// through the same model APIs the UI uses.
@MainActor
protocol ScriptedScenario {
    var openProjectID: UUID? { get }
    /// Open the agent Settings sheet on launch (screenshot scenes only).
    var opensAgentSettings: Bool { get }
    /// With the Settings sheet open, the screens already pushed, as taps would have (screenshot scenes only).
    var settingsPath: [SettingsDestination] { get }
    /// Settings scenes: the signing and runtime state to show instead of the real one (screenshot scenes only).
    var signingDemo: SigningRuntimeSnapshot? { get }
    /// Open the agent prompt sheet or start an agent run on launch (screenshot scenes only).
    var agentDemo: AgentDemoStart? { get }
    /// Files the demo run attaches to its first message, already staged.
    var stagedAttachments: [StagedAttachment] { get }
    /// Open `openProjectID` with the agent chat sheet presented (screenshot scenes only).
    var agentChat: AgentChatDemo? { get }
    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async
    /// The tab to open on; nil lands on Projects, where the scenarios drive their navigation stack.
    var initialTab: RootTab? { get }
    /// Present the Edit icon sheet for the first installed app (screenshot scene only).
    var editsFirstAppIcon: Bool { get }
    /// Present the Add to Home Screen sheet for the first installed app (screenshot scene only).
    var opensAddToHomeScreen: Bool { get }
    /// Present the export sheet for the first installed app, frozen in this phase (screenshot scenes only).
    var exportDemo: ExportDemo? { get }
    /// The store the export sheet names, instead of the detected one (screenshot scenes only).
    var exportStore: SigningStore? { get }
    /// After `driveHome`, open the running app's project (screenshot scene only).
    var opensRunningProject: Bool { get }
    /// Runs once the Apps tab is on screen (screenshot scenes and the home e2e).
    func driveHome(launcher: GuestLauncher, reload: @escaping @MainActor () -> Void) async
    /// After `drive`, open the Show log sheet for the launch's crash (screenshot scene only).
    var opensCrashLog: Bool { get }
    /// Open the project's Assets sheet on launch (screenshot scene only).
    var opensAssets: Bool { get }
    /// What Build Settings shows for Minimum iOS instead of the live value (screenshot scenes only): the simulator would
    /// otherwise say "(Simulator)" where an iPhone says "(this iPhone)".
    var minimumOSLabelOverride: String? { get }
    /// Open the project's Network Access sheet on launch (screenshot scene only).
    var opensNetworkAccess: Bool { get }
    /// Open the New Project sheet on launch (screenshot scene only).
    var opensTemplatePicker: Bool { get }
    /// The template the New Project sheet starts with selected (screenshot scenes only).
    var picksTemplate: ProjectTemplate? { get }
    /// Open the project's Notes sheet on launch (screenshot scenes only).
    var opensNotes: Bool { get }
    /// Open the project's Build Settings sheet on launch, with this text typed in the flag field (screenshot scenes only).
    var opensBuildSettings: Bool { get }
    var buildSettingsFlagDraft: String { get }
    var opensCheckpoints: Bool { get }
    /// The project tool sheets (Notes, Checkpoints) show as they do while an agent request runs (screenshot scenes only).
    var locksProjectTools: Bool { get }
    /// Open the project's Packages sheet in this state on launch (screenshot scenes only).
    var packagesDemo: PackagesDemo? { get }
    /// Open the project's Notifications sheet over this demo center on launch (screenshot scenes only).
    var notificationsDemo: NotificationsDemo? { get }
    /// Settings scenes: open this Developer tool shortly after the Developer screen appears, as a tap on its row would (screenshot scenes only).
    var opensDeveloperTool: DeveloperTool? { get }
    /// Load a project's chat at launch, and send a prompt, without opening the project (screenshot scenes only).
    var backgroundChat: (projectID: UUID, prompt: String?)? { get }
    /// The chat composer's draft changed (scripted checks read what the user would see).
    func composerChanged(_ draft: AttachmentDraft)
    /// Present the welcome flow with these screens pushed, whatever the saved flag says (screenshot scenes only).
    var welcomePath: [WelcomeDestination]? { get }
    /// Present the "Add an API key" sheet over Projects on launch (screenshot scenes only).
    var opensAddAPIKey: Bool { get }
    /// Import screenshot scenes: a scripted GitHub fetch and what to open.
    var importDemo: ImportDemo? { get }
    /// What's New screenshot scenes: the entries to show, and whether the launch sheet opens (screenshot scenes only).
    var whatsNewDemo: (entries: [WhatsNew.Entry], opensSheet: Bool)? { get }
}

extension ScriptedScenario {
    var opensAgentSettings: Bool { false }
    var settingsPath: [SettingsDestination] { [] }
    var signingDemo: SigningRuntimeSnapshot? { nil }
    var agentDemo: AgentDemoStart? { nil }
    var stagedAttachments: [StagedAttachment] { [] }
    var agentChat: AgentChatDemo? { nil }
    var initialTab: RootTab? { nil }
    var editsFirstAppIcon: Bool { false }
    var opensAddToHomeScreen: Bool { false }
    var exportDemo: ExportDemo? { nil }
    var exportStore: SigningStore? { nil }
    var opensRunningProject: Bool { false }
    var opensCrashLog: Bool { false }
    var opensAssets: Bool { false }
    var minimumOSLabelOverride: String? { nil }
    var opensNetworkAccess: Bool { false }
    var opensNotes: Bool { false }
    var opensBuildSettings: Bool { false }
    var buildSettingsFlagDraft: String { "" }
    var opensCheckpoints: Bool { false }
    var opensTemplatePicker: Bool { false }
    var picksTemplate: ProjectTemplate? { nil }
    var locksProjectTools: Bool { false }
    var packagesDemo: PackagesDemo? { nil }
    var notificationsDemo: NotificationsDemo? { nil }
    var backgroundChat: (projectID: UUID, prompt: String?)? { nil }
    var opensDeveloperTool: DeveloperTool? { nil }
    func driveHome(launcher: GuestLauncher, reload: @escaping @MainActor () -> Void) async {}
    func composerChanged(_ draft: AttachmentDraft) {}
    var welcomePath: [WelcomeDestination]? { nil }
    var opensAddAPIKey: Bool { false }
    var importDemo: ImportDemo? { nil }
    var whatsNewDemo: (entries: [WhatsNew.Entry], opensSheet: Bool)? { nil }
}

/// Dependencies shared by every editor screen. Built once by `EditorRootView`.
struct EditorEnvironment {
    let store: ProjectStore
    let builder: any ProjectBuilding
    let session: BuildSession
    let documents: URL
    /// Where guests are installed (`Applications/`, `Data/`). The project store and this root belong together: the
    /// orphan sweep reads one to judge the other, so a scratch store (the UI demo) gets a scratch install root.
    let installRoot: URL
    let scenario: (any ScriptedScenario)?
    let agentSettings: AgentSettingsModel
    let agent: AgentKit
    /// One agent chat per project; lives as long as the environment, not any view.
    let agentChats: AgentChatRegistry
    /// Where deep links and notification taps ask for a project's agent sheet.
    let router: AgentDeepLinkRouter
    /// Where `appwright://run/<id>` links and the Open App intent ask for an installed app to be launched.
    let runLinks: RunLinkRouter
    /// Whether Settings shows the Developer section.
    let developerTools: DeveloperToolsGate
    /// Runs export jobs one at a time, app-wide.
    let exportSerializer: ExportSerializer
    /// The optional GitHub token for importing private repos.
    let gitHubToken: GitHubTokenModel
    /// Imports from a zip or GitHub; one for the app, so an import survives the list view being rebuilt.
    let importModel: ProjectImportModel

    /// "27.2 (this iPhone)": the minimum iOS builds target now, and why.
    @MainActor func minimumOSLabel(projectSDK: String) -> String {
        if let override = scenario?.minimumOSLabelOverride { return override }
        return BuildPaths.live().toolchain.resolveTarget(platform: BuildPaths.target.platform,
                                                         deviceOS: ProcessInfo.processInfo.operatingSystemVersion,
                                                         projectSDK: projectSDK).label
    }

    /// Whether the ⋯ menu offers Packages: where the agent can add them, and in the screenshot scenes.
    @MainActor var offersPackages: Bool { agent.packages != nil || scenario?.packagesDemo != nil }

    /// The Packages sheet's model for `editor`'s project; nil where packages aren't offered.
    @MainActor
    func makePackagesModel(for editor: ProjectEditorModel) -> PackagesModel? {
        if let demo = scenario?.packagesDemo { return demo.model() }
        guard let setup = agent.packages else { return nil }
        return PackagesModel(manager: setup.manager(projectDirectory: store.directory(editor.project.id)),
                             imports: { editor.importedModules() })
    }

    @MainActor
    init(router: AgentDeepLinkRouter? = nil, runLinks: RunLinkRouter? = nil, store: ProjectStore, builder: any ProjectBuilding, session: BuildSession, documents: URL,
         installRoot: URL? = nil, scenario: (any ScriptedScenario)?, agentSettings: AgentSettingsModel,
         agent: AgentKit, agentChats: AgentChatRegistry? = nil, developerTools: DeveloperToolsGate? = nil,
         exportSerializer: ExportSerializer = ExportSerializer(), gitHubToken: GitHubTokenModel? = nil) {
        self.exportSerializer = exportSerializer
        self.gitHubToken = gitHubToken ?? GitHubTokenModel(store: KeychainKeyStore.gitHub)
        self.router = router ?? AgentDeepLinkRouter()
        self.runLinks = runLinks ?? RunLinkRouter()
        self.developerTools = developerTools ?? .live()
        self.store = store; self.builder = builder; self.session = session; self.documents = documents
        self.installRoot = installRoot ?? documents
        self.scenario = scenario; self.agentSettings = agentSettings; self.agent = agent
        let agentChats = agentChats ?? agent.makeChatRegistry(store: store, settings: agentSettings)
        self.agentChats = agentChats
        self.importModel = Self.makeImportModel(store: store, token: self.gitHubToken, packages: agent.packages,
                                                agentChats: agentChats, demo: scenario?.importDemo)
    }

    /// The live import model: GitHub fetches carry the token read at fetch time, packages resolve through the agent's
    /// package source, and Replace asks the chat registry whether the target's agent is busy.
    @MainActor
    private static func makeImportModel(store: ProjectStore, token: GitHubTokenModel, packages: PackageSetup?,
                                        agentChats: AgentChatRegistry, demo: ImportDemo?) -> ProjectImportModel {
        let importer = ProjectImporter(store: store)
        let fetch = GuardedFetch(fetcher: URLSessionAssetFetcher(), resolver: SystemHostResolver())
        let isBusy: @MainActor (UUID) -> Bool = demo?.isAgentBusy == true ? { _ in true } : { agentChats.isBusy(projectID: $0) }
        let fetchGitHub: ProjectImportModel.FetchGitHub = demo?.fetchGitHub ?? { @Sendable input, work in
            let current = await MainActor.run { token.token() }
            return try await GitHubRepoSource(fetch: fetch, token: current).fetch(input, into: work)
        }
        let resolve: ProjectImportModel.ResolvePackages = { staged in
            guard let packages else { return staged }
            return try await importer.resolvePackages(staged, source: packages.source, store: packages.store)
        }
        return ProjectImportModel(importer: importer, fetchGitHub: fetchGitHub, resolvePackages: resolve,
                                  isAgentBusy: isBusy, defaultSDKVersion: AppCatalog.defaultSDKVersion)
    }
}

/// Home screen: every project with its last build result. Create, rename, delete.
struct ProjectListView: View {
    let env: EditorEnvironment
    let onOpen: (UUID) -> Void
    /// Opens the new project with the chat sheet; its first request is already running.
    let onStartAgent: (UUID) -> Void
    /// The eval screens' screenshot scenes push the eval here; people reach it from Settings › Developer.
    let onEval: () -> Void

    @State private var rows: [ProjectResult] = []
    /// The icons of projects with an installed app, as the Apps tab shows them. The rest keep the source tile.
    @State private var installedIcons: [UUID: AppIcon] = [:]
    @State private var skippedCount = 0
    @State private var namePrompt: NamePrompt?
    @State private var isShowingNewProject = false
    @State private var nameDraft = ""
    @State private var projectToDelete: ProjectResult?
    @State private var errorMessage: String?
    @State private var sourceSharing = SourceSharing()
    @State private var isShowingAgentSettings = false
    /// An agent action without a usable key: the "Add an API key" sheet.
    @State private var isShowingAddKey = false
    @State private var isShowingAgentPrompt = false
    @State private var agentPromptSeed = ""
    @State private var importRequest: ImportRequest?
    @Environment(RuntimeServices.self) private var runtime

    var body: some View {
        List {
            if !rows.isEmpty {
                Section {
                    ForEach(rows) { row in
                        Button { onOpen(row.id) } label: { ProjectRow(result: row, installedIcon: installedIcons[row.id]) }
                            .foregroundStyle(.primary)
                            .swipeActions(edge: .trailing) {
                                Button("Delete", systemImage: "trash") { projectToDelete = row }.tint(.red)
                                Button("Rename", systemImage: "pencil") { prompt(NamePrompt(row: row)) }.tint(.indigo)
                            }
                            .contextMenu {
                                Button("Rename…", systemImage: "pencil") { prompt(NamePrompt(row: row)) }
                                Button("Share Source…", systemImage: "square.and.arrow.up.on.square") {
                                    sourceSharing.share(projectID: row.id, store: env.store)
                                }
                                Button("Delete", systemImage: "trash", role: .destructive) { projectToDelete = row }
                            }
                    }
                } footer: {
                    if skippedCount > 0 {
                        Text("\(BuildReport.count(skippedCount, "folder")) couldn't be read and \(skippedCount == 1 ? "is" : "are") hidden.")
                    }
                }
            }
        }
        // Outside the List: as a list row the actions were laid out at the screen bottom, under the tab bar.
        .overlay { if rows.isEmpty { emptyState } }
        .navigationTitle("Projects")
        .toolbar { toolbar }
        .task(id: env.session.lastBuildRevision) { reload() }
        .task { if env.scenario?.opensAgentSettings == true { isShowingAgentSettings = true } }
        .task { runAgentDemo() }
        .task { if env.scenario?.opensTemplatePicker == true { isShowingNewProject = true } }
        .onAppear(perform: reload)
        .sheet(isPresented: $isShowingAgentSettings) { SettingsSheet(env: env) }
        .sheet(isPresented: $isShowingAddKey) { AddAPIKeySheet(settings: env.agentSettings) }
        .task { if env.scenario?.opensAddAPIKey == true { isShowingAddKey = true } }
        .sheet(isPresented: $isShowingAgentPrompt) {
            NavigationStack {
                AgentPromptSheet(settings: env.agentSettings, initialPrompt: agentPromptSeed) { prompt, staged in
                    isShowingAgentPrompt = false
                    startAgent(prompt: prompt, staged: staged)
                }
            }
            .presentationDetents([.medium, .large])
        }
        .modifier(ProjectImportPresentation(model: env.importModel, hasToken: env.gitHubToken.hasToken,
                                            request: $importRequest, onImported: didImport,
                                            gitHubSeed: env.scenario?.importDemo?.gitHubText ?? ""))
        .task { await runImportDemo() }
        .sheet(isPresented: $isShowingNewProject) {
            NewProjectSheet(initialTemplate: env.scenario?.picksTemplate ?? .blank, onCreate: create)
        }
        .alert("Rename Project", isPresented: isPromptingName, presenting: namePrompt) { prompt in
            TextField("Name", text: $nameDraft)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { commit(prompt) }
                .disabled(!NameDraft.isSubmittable(nameDraft))
        }
        .confirmationDialog("Delete “\(projectToDelete?.name ?? "")”?", isPresented: isConfirmingDelete,
                            titleVisibility: .visible, presenting: projectToDelete) { row in
            Button("Delete Project", role: .destructive) { Task { await delete(row) } }
        } message: { _ in
            Text("Its files, installed app and app data will be removed. This can't be undone.")
        }
        .sourceSharing(sourceSharing)
        .alert("Something Went Wrong", isPresented: isShowingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Projects", systemImage: "swift")
        } description: {
            Text("Create a SwiftUI app, edit it here, and run it on this iPhone. Or describe one and let the agent build it.")
        } actions: {
            Button("New Project") { isShowingNewProject = true }.buttonStyle(.borderedProminent)
            Button("New with Agent", systemImage: "sparkles", action: newWithAgent).buttonStyle(.bordered)
            Menu("Import Project", systemImage: "square.and.arrow.down") { importItems }
                .buttonStyle(.bordered)
                .disabled(env.importModel.isWorking)
        }
    }

    /// Import Zip… and Import from GitHub…, in the + menu and the empty state.
    @ViewBuilder private var importItems: some View {
        Button("Import Zip…", systemImage: "doc.zipper") { importRequest = .zip }
        Button("Import from GitHub…", systemImage: "arrow.down.circle") { importRequest = .gitHub }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("New with Agent", systemImage: "sparkles", action: newWithAgent)
            Menu {
                Button("New Project", systemImage: "plus.square") { isShowingNewProject = true }
                Divider()
                importItems
            } label: {
                Label("Add", systemImage: "plus")
            }
            .disabled(env.importModel.isWorking)
        }
        // Its own group, trailing-most, where the Apps tab has it too.
        if #available(iOS 26, *) { ToolbarSpacer(.fixed, placement: .topBarTrailing) }
        ToolbarItem(placement: .topBarTrailing) { SettingsToolbarButton { isShowingAgentSettings = true } }
    }

    // MARK: Actions

    private struct NamePrompt: Identifiable {
        let row: ProjectResult
        var id: UUID { row.id }
    }

    private func prompt(_ kind: NamePrompt) {
        nameDraft = kind.row.name
        namePrompt = kind
    }

    private func commit(_ prompt: NamePrompt) {
        do {
            _ = try env.store.rename(prompt.row.id, to: nameDraft)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Creates the project from the chosen template and opens it.
    private func create(name: String, template: ProjectTemplate) throws {
        let project = try env.store.create(name: name, template: template)
        reload()
        onOpen(project.id)
    }

    /// Without a key for the chosen model, the agent can't run: explain and offer the providers instead of the prompt.
    private func newWithAgent() {
        guard env.agentSettings.canRunAgent else { isShowingAddKey = true; return }
        agentPromptSeed = ""
        isShowingAgentPrompt = true
    }

    /// Creates the project from the template, named after the prompt, sends the prompt as the chat's first
    /// request and opens the project with the chat sheet.
    private func startAgent(prompt: String, staged: [StagedAttachment] = []) {
        guard env.agentSettings.canRunAgent else { isShowingAddKey = true; return }
        do {
            let name = AgentProjectName.derive(prompt, existing: env.store.list().projects.map(\.name))
            let project = try env.store.create(name: name, isAutomaticName: true)
            reload()
            let session = env.agentChats.session(for: project)
            if !session.send(prompt, staged: staged) { errorMessage = session.lastError }
            onStartAgent(project.id)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Reloads the list and opens what was imported.
    private func didImport(_ project: Project) {
        reload()
        onOpen(project.id)
    }

    private func runImportDemo() async {
        guard let demo = env.scenario?.importDemo else { return }
        switch demo.start {
        case .gitHubSheet: importRequest = .gitHub
        case .gitHubSheetSubmitted(let text):
            importRequest = .gitHub
            try? await Task.sleep(for: .seconds(1))
            env.importModel.importGitHub(text)
        case .gitHub(let text): env.importModel.importGitHub(text)
        case .gitHubThenReplace(let text):
            env.importModel.importGitHub(text)
            while true {
                if case .needsChoice = env.importModel.phase { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            try? await Task.sleep(for: .seconds(1))
            env.importModel.replace()
        case .menu: await ImportDemo.openMenu(labeled: "Add")
        }
    }

    private func runAgentDemo() {
        switch env.scenario?.agentDemo {
        case .promptSheet(let text)?:
            agentPromptSeed = text
            isShowingAgentPrompt = true
        case .run(let text)?:
            startAgent(prompt: text, staged: env.scenario?.stagedAttachments ?? [])
        case .eval?:
            onEval()
        case nil:
            break
        }
    }

    /// Removes the installed app and its data first, then the project: if the uninstall fails the project stays, so
    /// the app can still be reached and the delete retried.
    private func delete(_ row: ProjectResult) async {
        // A running request would write agent/thread.json back into the deleted folder.
        guard !env.agentChats.isRunning(projectID: row.id) else {
            errorMessage = "The agent is still working on “\(row.name)”. Cancel its request in the project's Agent sheet, then delete it."
            return
        }
        do {
            try await ProjectDeletion.delete(projectID: row.id, store: env.store, launcher: runtime.launcher)
            env.agentChats.discard(projectID: row.id)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reload() {
        let listing = env.store.list()
        rows = listing.projects.map { ProjectResult(id: $0.id, name: $0.name, lastBuild: try? env.store.lastBuild($0.id)) }
        let installed = Set(GuestInstaller(root: env.installRoot).installedBundleIDs())
        installedIcons = Dictionary(uniqueKeysWithValues: listing.projects
            .filter { installed.contains($0.bundleID) }
            .map { ($0.id, $0.icon) })
        skippedCount = listing.skipped.count
    }

    private var isPromptingName: Binding<Bool> {
        Binding(get: { namePrompt != nil }, set: { if !$0 { namePrompt = nil } })
    }

    private var isConfirmingDelete: Binding<Bool> {
        Binding(get: { projectToDelete != nil }, set: { if !$0 { projectToDelete = nil } })
    }

    private var isShowingError: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }
}

private struct ProjectRow: View {
    let result: ProjectResult
    /// The built app's icon; nil until the project has an installed app.
    let installedIcon: AppIcon?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var tileSize: CGFloat = 42

    private var isLarge: Bool { dynamicTypeSize.isAccessibilitySize }

    /// Side by side normally; stacked at accessibility sizes so the name gets the whole row width.
    private var layout: AnyLayout {
        isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 14))
    }

    var body: some View {
        layout {
            icon
            VStack(alignment: .leading, spacing: 3) {
                Text(result.name).font(.body.weight(.medium)).lineLimit(isLarge ? nil : 1)
                subtitle.font(.subheadline).foregroundStyle(.secondary).lineLimit(isLarge ? nil : 1)
            }
            if !isLarge { Spacer(minLength: 8) }
            ResultIcon(succeeded: result.lastBuild?.succeeded).imageScale(isLarge ? .medium : .large)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    /// The same identity the Apps tab shows once the app is built; the Swift tile for a project not built yet.
    @ViewBuilder private var icon: some View {
        let side = min(tileSize, 56)
        if let installedIcon {
            AppIconView(icon: installedIcon, size: side)
        } else {
            RoundedRectangle(cornerRadius: side * 0.2237, style: .continuous)
                .fill(LinearGradient(colors: [.orange, .red], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: side, height: side)
                .overlay {
                    Image(systemName: "swift").font(.system(size: side * 0.46, weight: .semibold)).foregroundStyle(.white)
                }
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var subtitle: some View {
        if let last = result.lastBuild {
            Text("\(last.summary) · \(last.finishedAt, format: .relative(presentation: .named))")
        } else {
            Text("Not built yet")
        }
    }
}
