import EditRunKit
import SwiftUI

/// The root: Apps (launch-only grid, the default) and Projects (the editor's list). The guest cover is attached
/// here, so a launch from either tab presents the same way.
struct AppRootView: View {
    @State private var env: EditorEnvironment
    @State private var tab: RootTab
    @State private var path: [EditorRoute] = []
    @State private var spikeOwner = BackgroundSpikeOwner()
    @State private var welcome: WelcomeFlow
    @State private var whatsNew: WhatsNewFlow
    /// The entries the launch sheet shows; non-nil while it is up.
    @State private var whatsNewSheet: WhatsNewPresentation?
    /// Whether launch may offer the iOS SDK sheet: false when a screenshot scene states the SDK model itself.
    private let offersSDKSetup: Bool
    @Environment(RuntimeServices.self) private var runtime
    @Environment(SDKLibrary.self) private var sdkSetup

    init(env: EditorEnvironment, offersSDKSetup: Bool = true) {
        _env = State(initialValue: env)
        self.offersSDKSetup = offersSDKSetup
        let whatsNew = WhatsNewFlow(currentBuild: AppBuild.current, storage: Self.welcomeStorage(env.scenario))
        _whatsNew = State(initialValue: whatsNew)
        _welcome = State(initialValue: WelcomeFlow(storage: Self.welcomeStorage(env.scenario), onFinish: { whatsNew.markSeen() }))
        _tab = State(initialValue: RootTab.initial(scenarioIsActive: env.scenario != nil,
                                                   scenarioTab: env.scenario?.initialTab))
    }

    var body: some View {
        let agentStatus = env.agentChats.accessoryStatus
        TabView(selection: $tab) {
            AppsHomeView(env: env, launcher: runtime.launcher, onOpenProject: openProject,
                         onShowProjects: { tab = .projects })
                .agentStatusFallbackBar(agentStatus, open: openAgent)
                .tabItem { Label("Apps", systemImage: "square.grid.2x2.fill") }
                .tag(RootTab.apps)
            EditorRootView(env: env, path: $path)
                .agentStatusFallbackBar(agentStatus, isVisible: path.isEmpty, open: openAgent)
                .tabItem { Label("Projects", systemImage: "folder.fill") }
                .tag(RootTab.projects)
        }
        .agentStatusAccessory(agentStatus, open: openAgent)
        .environment(spikeOwner)
        .sheet(isPresented: Binding(get: { welcome.isPresented }, set: { if !$0 { welcome.finish() } })) {
            WelcomeSheet(flow: welcome, settings: env.agentSettings)
        }
        .sheet(item: $whatsNewSheet, onDismiss: whatsNewDismissed) { presentation in
            WhatsNewSheet(entries: presentation.entries) { whatsNewSheet = nil }
        }
        .environment(\.whatsNewEntries, env.scenario?.whatsNewDemo?.entries ?? WhatsNew.entries)
        .animation(.default, value: env.runLinks.notice)
        .task(id: env.runLinks.notice) { await clearRunLinkNoticeLater() }
        .guestPresentation(runtime.launcher, store: env.store, builder: env.builder)
        .onAppear {
            let launcher = runtime.launcher
            launcher.screenshotHandler = { id, png in attachScreenshot(png, to: id, launcher: launcher) }
        }
        #if DEBUG
        .task { autostartSpike() }
        #endif
        .onChange(of: env.router.request) { _, request in route(request) }
        .task {
            offerLaunchSheets()
            if let id = env.scenario?.openProjectID { path = [.project(id)] }
            startBackgroundChatDemo()
            route(env.router.request)
            // Scripted scenarios and the UI demo run their own stores and must never trigger a sweep.
            if env.scenario == nil {
                StartupSweep.runOnce(store: env.store, installRoot: env.installRoot, documents: env.documents)
                // After the sweep, so a stale activity never outlives a launch; never while a request could be running.
                await LiveActivityController.endOrphansOnce()
            }
            // Ready: after the sweep, which judges installed apps against projects, so a link that opened the app
            // never launches something the sweep is about to remove.
            env.runLinks.attach { openRunLink($0) }
        }
    }

    /// At launch: the welcome flow on a fresh install, otherwise the iOS SDK sheet when the SDK is missing or out of
    /// date. Scripted scenarios never see the welcome flow unless they ask for it.
    private func offerLaunchSheets() {
        #if DEBUG
        WhatsNew.assertSymbolsExist()
        #endif
        if let demo = env.scenario?.whatsNewDemo {
            if demo.opensSheet { whatsNewSheet = WhatsNewPresentation(entries: demo.entries) }
            return
        }
        if let path = env.scenario?.welcomePath {
            welcome.presentIfFirstRun(hasProjects: false, hasAgentKey: false)
            welcome.path = path
            return
        }
        if env.scenario == nil,
           welcome.presentIfFirstRun(hasProjects: !env.store.list().projects.isEmpty, hasAgentKey: env.agentSettings.hasAnyAgentKey) {
            return
        }
        // The SDK sheet waits for What's New to go away, so two sheets never compete.
        if offerWhatsNew() { return }
        if offersSDKSetup { sdkSetup.offerSetupIfNeeded() }
    }

    /// The What's New sheet for the entries this build adds, or just marks the build seen when it has none (a hotfix).
    /// Never alongside the welcome flow; scripted scenarios never see it unless they ask for it.
    /// Returns whether the sheet is showing.
    private func offerWhatsNew() -> Bool {
        guard env.scenario == nil, !welcome.isPresented else { return false }
        let pending = whatsNew.pending()
        guard !pending.isEmpty else { whatsNew.markSeen(); return false }
        whatsNewSheet = WhatsNewPresentation(entries: pending)
        return true
    }

    /// Continue or a swipe: the build counts as seen, then the iOS SDK offer that waited behind the sheet.
    private func whatsNewDismissed() {
        whatsNew.markSeen()
        if env.scenario == nil, offersSDKSetup { sdkSetup.offerSetupIfNeeded() }
    }

    /// The app's defaults; a wiped private domain for a scene that shows the flow, so screenshots never set the real flag.
    private static func welcomeStorage(_ scenario: (any ScriptedScenario)?) -> UserDefaults {
        #if DEBUG
        if scenario?.welcomePath != nil { return WelcomeDemoScenario.flagStorage() }
        if scenario?.whatsNewDemo != nil { return WelcomeDemoScenario.flagStorage() }
        #endif
        return .standard
    }

    #if DEBUG
    /// Simulator smoke for the Phase 0 spike: `-bg-spike` runs a short scenario with no UI taps.
    private func autostartSpike() {
        guard CommandLine.arguments.contains("-bg-spike") else { return }
        var options = BackgroundSpike.Options()
        options.rounds = 2; options.turnDelay = .seconds(1)
        spikeOwner.spike(for: env).start(options)
    }
    #endif

    /// A deep link or notification tap (the user's own choice) goes to the project; its screen opens the sheet. A run
    /// that is only waiting for the sheet never moves the user: the sheet opens if that project's screen is up, and
    /// otherwise the Live Activity and the notification are how the user finds out.
    private func route(_ request: AgentDeepLinkRouter.Request?) {
        guard let request, request.navigates else { return }
        tab = .projects
        if case .project(let id, _)? = path.last, id == request.projectID { return }
        path = [.project(request.projectID)]
    }

    /// The run bar's screenshot: into the project's chat draft, then back to the editor with that chat open. Nothing is sent.
    private func attachScreenshot(_ png: Data, to id: UUID, launcher: GuestLauncher) -> IncomingAttachments.Outcome {
        guard let project = try? env.store.load(id) else { return .failed }
        let outcome = env.agentChats.session(for: project).receiveScreenshot(png)
        guard outcome == .queued else { return outcome }
        launcher.back()
        openAgent(id)
        return outcome
    }

    /// The agent accessory: the Projects tab, with that project pushed and its chat open.
    /// A project already on top ignores a re-push (it reads `presentsAgent` once), so its screen is asked through the router.
    private func openAgent(_ id: UUID) {
        tab = .projects
        if case .project(let top, _)? = path.last, top == id {
            env.router.open(projectID: id)
        } else {
            path = [.project(id, presentsAgent: true)]
        }
    }

    /// Screenshot scenes: a chat request running (or questions waiting) while the user is on a list.
    private func startBackgroundChatDemo() {
        guard let demo = env.scenario?.backgroundChat, let project = try? env.store.load(demo.projectID) else { return }
        let session = env.agentChats.session(for: project)
        session.load()
        if let prompt = demo.prompt { session.send(prompt) }
    }

    /// `appwright://run/<id>` (a home screen icon, the Open App intent): launch the installed build. A project that was
    /// never built opens with a notice, and a project that is gone lands on Apps with one.
    private func openRunLink(_ id: UUID) {
        let installer = GuestInstaller(root: env.installRoot)
        let resolver = RunLinkResolver(project: { try? env.store.load($0) },
                                       isInstalled: { (try? installer.installed(bundleId: $0)) != nil })
        switch resolver.outcome(for: id) {
        case .launch(let projectID, let bundleID):
            env.runLinks.clearNotice()
            Task { await runtime.launcher.openInstalled(bundleId: bundleID, projectID: projectID) }
        case .needsBuild(let projectID):
            openProject(projectID)
            showRunLinkNotice(RunLinkError.needsBuildMessage)
        case .unknown:
            path = []
            tab = .apps
            showRunLinkNotice(RunLinkError.noSuchAppMessage)
        }
    }

    private func showRunLinkNotice(_ message: String) {
        env.runLinks.show(notice: message)
        AccessibilityNotification.Announcement(message).post()
    }

    private func clearRunLinkNoticeLater() async {
        guard env.runLinks.notice != nil else { return }
        try? await Task.sleep(for: .seconds(6))
        if !Task.isCancelled { env.runLinks.clearNotice() }
    }

    /// Open project from an app's menu: the Projects tab, with that project pushed.
    private func openProject(_ id: UUID) {
        path = [.project(id)]
        tab = .projects
    }
}
