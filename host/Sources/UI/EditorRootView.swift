import EditRunKit
import SwiftUI

/// The Projects tab: project list → project screen. The navigation path is owned by `AppRootView`, so the Apps tab
/// can open a project here.
struct EditorRootView: View {
    let env: EditorEnvironment
    @Binding var path: [EditorRoute]

    var body: some View {
        NavigationStack(path: $path) {
            ProjectListView(env: env, onOpen: { path.append(.project($0)) }, onStartAgent: startAgent,
                            onEval: { path.append(.eval) })
                .navigationDestination(for: EditorRoute.self) { route in
                    switch route {
                    case .project(let id, let presentsAgent):
                        ProjectScreen(id: id, env: env, presentsAgent: presentsAgent)
                    case .eval:
                        AgentEvalView(env: env)
                    }
                }
        }
    }

    private func startAgent(_ projectID: UUID) {
        path.append(.project(projectID, presentsAgent: true))
    }

}

enum EditorRoute: Hashable {
    /// `presentsAgent` opens the editor with the agent chat sheet (New with Agent).
    case project(UUID, presentsAgent: Bool = false)
    case eval
}

extension EditorEnvironment {
    /// Production wiring: the real pipeline. In DEBUG builds only, launch arguments pick a harness scenario:
    /// `-ui-demo <scene>` (seeded scratch store, stub builder, for screenshots), `-e2e` (a real build loop), `-home-e2e` (the Apps home screen),
    /// `-agent-e2e` (a scripted agent run), `-agent-live` (one real API run) and `-docs-probe` (real Apple docs fetches, no Claude) and `-assets-probe` (one real picture download, no Claude). Release ignores them all.
    @MainActor
    static func live(launcher: GuestLauncher, router sharedRouter: AgentDeepLinkRouter? = nil,
                     runLinks: RunLinkRouter? = nil,
                     arguments: [String] = DebugLaunch.arguments) -> EditorEnvironment {
        let router = sharedRouter ?? AgentDeepLinkRouter()
        let runLinks = runLinks ?? RunLinkRouter()
        let documents = URL.documentsDirectory
        let session = BuildSession()
        #if DEBUG
        if let scene = UIDemo.Scene.fromLaunchArguments(arguments) {
            let store = UIDemo.projectStore()
            let demo = UIDemo.seed(scene, store: store)
            let stub = StubProjectBuilder(store: store)
            if scene.isCrash { stub.scriptedCrash = UIDemo.demoCrash }
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: stub, session: session,
                                     documents: documents, installRoot: UIDemo.installRoot, scenario: demo,
                                     agentSettings: AgentSettings.demo(key: scene.hasDemoKey ? "dummy" : nil,
                                                                        searchKey: scene.hasDemoSearchKey ? "demo-search-key" : nil,
                                                                        providerKeys: scene.demoProviderKeys, models: scene.demoModels),
                                     agent: AgentDemo.kit(scene.agentScript ?? .running,
                                                          evalScene: scene.isEval ? scene : nil, store: store,
                                                          stub: stub, documents: documents,
                                                          background: scene == .agentChatBackgroundOff ? AgentBackgroundOffDemo.services() : nil))
        }
        #endif
        #if DEBUG
        if arguments.contains(DocsProbe.flag) { DocsProbe.start(documents: documents) }
        if arguments.contains(NotifyHookProbe.flag) { NotifyHookProbe.start(documents: documents) }
        if arguments.contains(GuestNotificationDump.flag) { GuestNotificationDump.start(documents: documents) }
        if arguments.contains(NotificationPermissionRequest.flag) { NotificationPermissionRequest.start(documents: documents) }
        if arguments.contains(AssetsProbe.flag) { AssetsProbe.start(documents: documents) }
        if arguments.contains(PackageBuildCheck.flag) { PackageBuildCheck.start(documents: documents) }
        #endif
        let model = ProjectBuildModel.live(launcher: launcher)
        let store = ProjectStore(root: model.projectsRoot, didChangeProjects: AppShortcutsRefresh.update,
                                defaultSDKVersion: AppCatalog.defaultSDKVersion)
        let agentSettings = AgentSettings.live()
        let agent = AgentKit.live(model: model, documents: documents,
                                  background: .live(router: router))
        #if DEBUG
        if let live = AgentLiveScenario.fromLaunchArguments(arguments, environment: ProcessInfo.processInfo.environment,
                                                            store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: live, agentSettings: live.settings, agent: live.kit)
        }
        if let welcome = WelcomeDemoScenario.fromLaunchArguments(arguments) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: welcome, agentSettings: welcome.settings, agent: agent)
        }
        if let whatsNew = WhatsNewDemoScenario.fromLaunchArguments(arguments) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: whatsNew, agentSettings: whatsNew.settings, agent: agent)
        }
        if let settingsDemo = SettingsDemoScenario.fromLaunchArguments(arguments) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: settingsDemo, agentSettings: settingsDemo.settings, agent: agent,
                                     developerTools: settingsDemo.developerTools)
        }
        // Before the plain chat scenario: it shares `-agent-chat-e2e` and adds `-provider openai`.
        if let provider = AgentChatProviderE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: provider, agentSettings: provider.settings, agent: provider.kit)
        }
        if let chatE2E = AgentChatE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: chatE2E, agentSettings: chatE2E.settings, agent: chatE2E.kit)
        }
        if let history = AgentChatHistoryE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: history, agentSettings: history.settings, agent: history.kit)
        }
        if let retry = AgentChatRetryE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: retry, agentSettings: retry.settings, agent: retry.kit)
        }
        if let answer = AgentChatAnswerE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: answer, agentSettings: answer.settings, agent: answer.kit)
        }
        if let steer = AgentSteerE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: steer, agentSettings: steer.settings, agent: steer.kit)
        }
        if let review = AgentChatReviewE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: review, agentSettings: review.settings, agent: review.kit)
        }
        if let background = AgentChatBackgroundE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: background, agentSettings: background.settings, agent: background.kit)
        }
        if let agentE2E = AgentE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: agentE2E, agentSettings: AgentSettings.demo(key: "dummy"),
                                     agent: agentE2E.kit)
        }
        if let stepsE2E = AgentStepsE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: stepsE2E, agentSettings: AgentSettings.demo(key: "dummy"), agent: stepsE2E.kit)
        }
        if let frameworksE2E = FrameworksE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: frameworksE2E, agentSettings: AgentSettings.demo(key: "dummy"), agent: agent)
        }
        if let exportE2E = ExportE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: exportE2E, agentSettings: agentSettings, agent: agent)
        }
        if let homeE2E = HomeE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: homeE2E, agentSettings: agentSettings, agent: agent)
        }
        if let notifyE2E = NotifyE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: notifyE2E, agentSettings: agentSettings, agent: agent)
        }
        if let screenshotE2E = ScreenshotE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: screenshotE2E, agentSettings: AgentSettings.demo(key: "dummy"), agent: agent)
        }
        if let templateE2E = TemplateE2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: templateE2E, agentSettings: agentSettings, agent: agent)
        }
        if let e2e = E2EScenario.fromLaunchArguments(arguments, store: store, documents: documents, model: model) {
            return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                     scenario: e2e, agentSettings: agentSettings, agent: agent)
        }
        #endif
        return EditorEnvironment(router: router, runLinks: runLinks, store: store, builder: model, session: session, documents: documents,
                                 scenario: nil, agentSettings: agentSettings, agent: agent)
    }
}
