import EditRunKit
import Foundation
import UIKit

/// What the agent screens need to start a run: a backend for the key and model, a builder, the final launch and
/// where run records go. `live` talks to the model's provider; `demo` replays a ScriptedBackend for screenshots.
struct AgentKit {
    let makeBackend: @MainActor (_ key: String, _ model: AgentModel) -> any AgentBackend
    let makeBuilder: @MainActor () -> any AgentBuilding
    let launch: @MainActor () async -> Void
    let runsRoot: URL
    /// Turn and failed-build limits for each run (the live smoke lowers them to cap spend).
    let caps: AgentRunner.Caps
    /// The eval set and a backend per prompt (by index). Live: `EvalPrompts.all`, one fresh API backend each.
    let evalPrompts: [String]
    let makeEvalBackend: @MainActor (_ key: String, _ model: AgentModel, _ index: Int) -> any AgentBackend
    /// Whether the device has an SF Symbol of that name; `set_app_icon` refuses names it doesn't.
    let isKnownSymbol: @Sendable (String) -> Bool
    /// Builds the handler behind the agent's `run` tool and final check for one chat, given its builder and a way to
    /// find the current run's folder. Nil where running isn't available (screenshots); the eval has its own, `makeEvalAppRunner`.
    let makeAppRunner: (@MainActor (_ builder: any AgentBuilding, _ runFolder: @escaping @MainActor () -> URL?) -> AgentRunHandler?)?
    /// The same for an eval run: the final check closes a healthy app instead of leaving it open over the eval screen.
    let makeEvalAppRunner: (@MainActor (_ builder: any AgentBuilding, _ runFolder: @escaping @MainActor () -> URL?) -> AgentRunHandler?)?
    /// Called with every chat `makeChat` creates (the live smoke uses it to answer questions). Nil in the app.
    let chatCreated: (@MainActor (AgentChatSession) -> Void)?
    /// The design guide and Apple docs behind the `design_guide` and `apple_docs` tools. Nil where they aren't offered.
    let reference: AgentReference?
    /// Fetches `download_asset` files into projects. Nil where downloads aren't offered (the eval, screenshots).
    let assets: (any AssetDownloading)?
    /// The agent's own web access (`read_page`, `web_search`). Nil where it isn't offered (the eval).
    let web: AgentWeb?
    /// Where `add_package` gets Swift packages. Nil where packages aren't offered (the eval, screenshots).
    let packages: PackageSetup?
    /// Whether a Brave Search key exists right now. A new chat offers `web_search` only if so.
    let hasSearchKey: @Sendable () -> Bool
    /// Whether the iOS SDK is installed right now. A new chat offers `build` and `run` only if so.
    let isBuildAvailable: @Sendable (_ projectSDK: String) -> Bool
    /// The minimum iOS builds target right now, for the system prompt of a new chat; nil where it isn't known.
    let minimumOS: @Sendable (_ projectSDK: String) -> String?
    /// Background running (continued task, Live Activity, notifications). Nil where requests stay in the foreground.
    let background: BackgroundServices?
    /// The model that titles chats; nil falls back to the prompt's first line. The app uses Apple's on-device model.
    let titler: (any ChatTitling)?

    /// Without `makeEvalBackend`, each eval prompt gets a fresh `makeBackend` backend.
    init(makeBackend: @escaping @MainActor (_ key: String, _ model: AgentModel) -> any AgentBackend,
         makeBuilder: @escaping @MainActor () -> any AgentBuilding,
         launch: @escaping @MainActor () async -> Void,
         runsRoot: URL,
         caps: AgentRunner.Caps = AgentRunner.Caps(),
         evalPrompts: [String] = EvalPrompts.all,
         makeEvalBackend: (@MainActor (_ key: String, _ model: AgentModel, _ index: Int) -> any AgentBackend)? = nil,
         isKnownSymbol: @escaping @Sendable (String) -> Bool = { UIImage(systemName: $0) != nil },
         makeAppRunner: (@MainActor (_ builder: any AgentBuilding, _ runFolder: @escaping @MainActor () -> URL?) -> AgentRunHandler?)? = nil,
         makeEvalAppRunner: (@MainActor (_ builder: any AgentBuilding, _ runFolder: @escaping @MainActor () -> URL?) -> AgentRunHandler?)? = nil,
         chatCreated: (@MainActor (AgentChatSession) -> Void)? = nil,
         reference: AgentReference? = nil,
         assets: (any AssetDownloading)? = nil,
         web: AgentWeb? = nil,
         packages: PackageSetup? = nil,
         hasSearchKey: @escaping @Sendable () -> Bool = { false },
         isBuildAvailable: @escaping @Sendable (_ projectSDK: String) -> Bool = { _ in true },
         minimumOS: @escaping @Sendable (_ projectSDK: String) -> String? = { _ in nil },
         background: BackgroundServices? = nil,
         titler: (any ChatTitling)? = nil) {
        self.web = web
        self.packages = packages
        self.hasSearchKey = hasSearchKey
        self.isBuildAvailable = isBuildAvailable
        self.minimumOS = minimumOS
        self.titler = titler
        self.assets = assets
        self.background = background
        self.reference = reference
        self.makeAppRunner = makeAppRunner
        self.makeEvalAppRunner = makeEvalAppRunner
        self.isKnownSymbol = isKnownSymbol
        self.chatCreated = chatCreated
        self.makeBackend = makeBackend
        self.makeBuilder = makeBuilder
        self.launch = launch
        self.runsRoot = runsRoot
        self.caps = caps
        self.evalPrompts = evalPrompts
        self.makeEvalBackend = makeEvalBackend ?? { key, model, _ in makeBackend(key, model) }
    }

    /// The chat for one project. The key and the model choice are read from `settings` on every request, so the
    /// session never holds the key.
    @MainActor
    func makeChat(project: Project, store: ProjectStore, settings: AgentSettingsModel) -> AgentChatSession {
        let session = AgentChatSession(project: project, dependencies: .init(
            makeBackend: makeBackend, builder: makeBuilder(), isKnownSymbol: isKnownSymbol, store: store, runsRoot: runsRoot,
            loadKey: { settings.loadKey(for: $0) }, selectedModel: { settings.model },
            resolveModel: { settings.resolve($0, $1) },
            launch: launch, setIdleTimerDisabled: { UIApplication.shared.isIdleTimerDisabled = $0 },
            makeAppRunner: makeAppRunner, reference: reference, assets: assets, web: web, packages: packages, hasSearchKey: hasSearchKey,
            isBuildAvailable: isBuildAvailable, minimumOS: minimumOS, background: background, caps: caps,
            titleGenerator: ChatTitleGenerator(model: titler)))
        chatCreated?(session)
        return session
    }

    @MainActor
    func makeChatRegistry(store: ProjectStore, settings: AgentSettingsModel) -> AgentChatRegistry {
        AgentChatRegistry { makeChat(project: $0, store: store, settings: settings) }
    }

    /// Real API (with retry on 429/529/network) and the real build pipeline; only the final build launches.
    /// `launch` (the app-wide latest build) serves the Stage 4 run screen; chats launch through their own
    /// `AgentBuildAdapter`, which targets the build the request made.
    @MainActor
    static func live(model: ProjectBuildModel, documents: URL, background: BackgroundServices? = nil) -> AgentKit {
        AgentKit(makeBackend: { key, model in LiveBackends.make(key: key, model: model) },
                 makeBuilder: { AgentBuildAdapter(model: model) },
                 launch: { await model.launchLastBuild() },
                 runsRoot: documents.appendingPathComponent("runs"),
                 makeAppRunner: Self.appRunner(model: model),
                 makeEvalAppRunner: Self.appRunner(model: model, leavesAppOpen: false),
                 reference: Self.liveReference(),
                 assets: AssetDownloader(fetcher: URLSessionAssetFetcher(), resolver: SystemHostResolver()),
                 web: liveWeb(), packages: livePackages(), hasSearchKey: { (try? KeychainKeyStore.braveSearch.readKey()) != nil },
                 isBuildAvailable: { BuildPaths.live().isSDKInstalled(version: $0) },
                 minimumOS: {
                     BuildPaths.live().toolchain.resolveTarget(platform: BuildPaths.target.platform,
                                                               deviceOS: ProcessInfo.processInfo.operatingSystemVersion,
                                                               projectSDK: $0).minOS
                 },
                 background: background, titler: ChatTitlerFactory.make())
    }

    /// GitHub tags and archives over the guarded fetcher; sources are cached where the build pipeline reads them.
    static func livePackages(caches: URL = BuildPaths.live().caches.resolvingSymlinksInPath()) -> PackageSetup {
        .github(fetcher: URLSessionAssetFetcher(), resolver: SystemHostResolver(), caches: caches)
    }

    /// Page reads over the guarded fetcher (15 s, text types, cached for a day in Caches) and Brave Search over its own
    /// private session. The Brave key is read from the Keychain on every search and never held.
    static func liveWeb(caches: URL = .cachesDirectory) -> AgentWeb {
        let fetcher = WebPageFetcher(fetcher: URLSessionAssetFetcher(timeout: 15, accept: WebPageFetcher.acceptHeader),
                                     resolver: SystemHostResolver())
        let reader = WebPageReader(fetcher: fetcher, cache: FileWebPageCache(directory: caches.appendingPathComponent("WebPages")))
        let configuration = URLSessionTransport.makeConfiguration()
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 15
        // The token travels in a header: a redirect must never carry it to another origin.
        let transport = URLSessionTransport(session: URLSessionTransport.makeNonRedirectingSession(configuration: configuration))
        let search = BraveSearchClient(transport: transport, key: { (try? KeychainKeyStore.braveSearch.readKey()) ?? nil })
        return AgentWeb(reader: reader, search: search)
    }

    /// The bundled guide and the real Apple docs fetch, cached on the device for a week (the OS may purge the cache).
    static func liveReference(bundle: Bundle = .main, caches: URL = .cachesDirectory) -> AgentReference {
        AgentReference(guide: BundleDesignGuideProvider(bundle: bundle),
                       docs: AppleDocsLookup(fetcher: URLSessionDocsFetcher(),
                                             cache: FileDocsCache(directory: caches.appendingPathComponent("AppleDocs"))))
    }

    /// The `run` tool's handler for chats that compile through `model`'s pipeline and launch in its launcher.
    /// `leavesAppOpen` false (the eval) always closes the app after the final check, whatever the user's launch setting.
    @MainActor
    static func appRunner(model: ProjectBuildModel, leavesAppOpen: Bool = true)
        -> @MainActor (any AgentBuilding, @escaping @MainActor () -> URL?) -> AgentRunHandler? {
        { builder, runFolder in
            guard let builds = builder as? any AgentAppLaunching else { return nil }
            let checker = AgentAppCheckRunner(builds: builds, launcher: model.launcher,
                                              launchesAfterBuild: { leavesAppOpen && model.launchesAfterBuild }, runFolder: runFolder)
            return { try await checker.run($0) }
        }
    }
}
