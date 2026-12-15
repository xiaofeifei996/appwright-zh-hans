import EditRunKit
import SwiftUI
import UserNotifications

@main
struct OnDeviceSwiftApp: App {
    /// Stage 6: the embedded LiveContainer runtime and the signing certificate.
    @State private var runtime: RuntimeServices
    /// Deep links and notification taps that ask for a project's agent sheet.
    @State private var router: AgentDeepLinkRouter
    /// `appwright://run/<id>` links and the Open App intent: launch an installed app once the app is ready.
    @State private var runLinks: RunLinkRouter
    /// A .p12 opened from Files or a share sheet; the presenter shows its password prompt over whatever screen is up.
    @State private var incomingP12: IncomingP12Router
    @State private var incomingP12Presenter: IncomingP12Presenter
    /// The notification center keeps its delegate weakly.
    @State private var notificationDelegate: AgentNotificationDelegate
    /// Getting the iOS SDK; gates building app-wide.
    @State private var sdkSetup: SDKLibrary
    /// The live SDK model, which launch may offer; screenshot scenes state theirs.
    private let isSDKSetupLive: Bool

    init() {
        SpawnProbe.exitIfChild()
        let runtime = RuntimeServices.live(installRoot: Self.installRoot(DebugLaunch.arguments),
                                           agentChecks: Self.agentChecks(DebugLaunch.arguments),
                                           notificationCenter: Self.notificationCenter(DebugLaunch.arguments))
        _runtime = State(initialValue: runtime)
        let incomingP12 = IncomingP12Router(ownedFolders: IncomingP12Router.systemOwnedFolders)
        let incomingP12Presenter = IncomingP12Presenter(router: incomingP12) { await runtime.importFile($0, password: $1) }
        incomingP12Presenter.startObserving()
        _incomingP12 = State(initialValue: incomingP12)
        _incomingP12Presenter = State(initialValue: incomingP12Presenter)
        let router = AgentDeepLinkRouter()
        // Created before the delegate: a built app's notification (P-12) carries a run link.
        let runLinks = RunLinkRouter()
        let delegate = AgentNotificationDelegate { AgentNotificationDelegate.route($0, agent: router, runLinks: runLinks) }
        UNUserNotificationCenter.current().delegate = delegate
        _router = State(initialValue: router)
        AppIntentDependencies.register(runLinks: runLinks, store: Self.projectStore(DebugLaunch.arguments))
        _runLinks = State(initialValue: runLinks)
        Task { AppShortcutsRefresh.update() }
        let installRoot = Self.installRoot(DebugLaunch.arguments)
        Task.detached(priority: .utility) { GuestInstaller(root: installRoot).sweepAbandonedSnapshots() }
        // Module caches used to be one per target; each SDK version has its own now, so the old folders are dead weight.
        let caches = BuildPaths.live().caches
        Task.detached(priority: .utility) {
            ModuleCachePath.removeLegacy(in: caches, targets: RunConfig.Target.allCases.map(\.rawValue))
        }
        #if DEBUG
        // Scripts can't tap the system's "Open in Appwright?" prompt that `simctl openurl` raises, so `-open-run-link <url>`
        // hands the link to the same router at launch, where it waits for the app to be ready like a cold-start link.
        if let i = DebugLaunch.arguments.firstIndex(of: "-open-run-link"), i + 1 < DebugLaunch.arguments.count,
           let url = URL(string: DebugLaunch.arguments[i + 1]) {
            runLinks.handle(url)
        }
        #endif
        _notificationDelegate = State(initialValue: delegate)
        let (sdkSetup, isLive) = Self.makeSDKSetup(DebugLaunch.arguments)
        _sdkSetup = State(initialValue: sdkSetup)
        isSDKSetupLive = isLive
        // The editor root decides between the welcome flow and this sheet; the Lab has no welcome flow.
        if isLive, Self.isLabLaunch(DebugLaunch.arguments) { sdkSetup.offerSetupIfNeeded() }
        sdkSetup.emptyTrashIfIdle()
        ToolchainLock.onChange { held in Task { @MainActor in sdkSetup.buildRunningChanged(held) } }
    }

    /// The live model, and whether it is the live one; screenshot scenes state their own.
    static func makeSDKSetup(_ args: [String]) -> (model: SDKLibrary, isLive: Bool) {
        #if DEBUG
        if let demo = SettingsDemoScenario.sdkSetup(args) { return (demo, false) }
        #endif
        return (SDKLibrary.live(catalog: AppCatalog.shared, projectsRoot: BuildPaths.live().projectsRoot,
                                bundleResources: Bundle.main.resourceURL!, buildPlatform: BuildPaths.target.platform), true)
    }

    /// Where guests install. The UI demo runs on a scratch project store, so it gets a scratch install root too.
    static func installRoot(_ args: [String]) -> URL {
        #if DEBUG
        if UIDemo.Scene.fromLaunchArguments(args) != nil { return UIDemo.installRoot }
        #endif
        return .documentsDirectory
    }

    /// The project store the Open App intent reads; the same root `EditorEnvironment.live` builds its store on.
    static func projectStore(_ args: [String]) -> ProjectStore {
        #if DEBUG
        if UIDemo.Scene.fromLaunchArguments(args) != nil { return UIDemo.projectStore() }
        #endif
        return ProjectStore(root: BuildPaths.live().projectsRoot, defaultSDKVersion: AppCatalog.defaultSDKVersion)
    }

    /// Guest notifications' center (P-12): Appwright's own, except in the notify e2e, which grants authorization
    /// without the system alert.
    static func notificationCenter(_ args: [String]) -> (any GuestNotificationCenter)? {
        #if DEBUG
        if let center = NotifyE2EScenario.center(for: args) { return center }
        #endif
        return nil
    }

    /// The agent-check state. UI demo scenes get one whose Done and toast never time out, for the screenshots.
    static func agentChecks(_ args: [String]) -> AgentCheckTracker? {
        #if DEBUG
        if let scene = UIDemo.Scene.fromLaunchArguments(args) { return AgentCheckDemo.tracker(for: scene) }
        #endif
        return nil
    }

    var body: some Scene {
        WindowGroup {
            Group {
                // Scripted spike/Gate 0 runs (sim-run.sh, sim-gate0.sh) still boot straight into the Lab.
                if Self.isLabLaunch(DebugLaunch.arguments) {
                    ContentView()
                } else if Self.isActivityGallery(DebugLaunch.arguments) {
                    Self.activityGallery
                } else if let stage = Self.liveProgressStage(DebugLaunch.arguments) {
                    Self.liveProgressDemo(stage)
                } else {
                    AppRootView(env: .live(launcher: runtime.launcher, router: router, runLinks: runLinks),
                                offersSDKSetup: isSDKSetupLive)
                }
            }
            .environment(runtime)
            .environment(sdkSetup)
            .environment(incomingP12)
            .sheet(isPresented: Bindable(sdkSetup).isPresentingSetup) { SDKSetupSheet().environment(sdkSetup) }
            // SideStore's and AltStore's certificate export calls back with appwright://certificate?cert=…&password=….
            // An agent link opens the project's sheet, a run link launches the app; anything else falls through to the runtime.
            // A .p12 or .pfx file goes to the same password prompt as Settings' "Import from file".
            .onOpenURL { if !router.handle($0) && !runLinks.handle($0) && !incomingP12.handle($0) { runtime.handleOpenURL($0) } }
        }
    }

    /// `-ui-demo agent-activity` draws the Live Activity layouts instead of the app (DEBUG only).
    static func isActivityGallery(_ args: [String]) -> Bool {
        #if DEBUG
        [.agentActivity, .agentActivityLarge].contains(UIDemo.Scene.fromLaunchArguments(args))
        #else
        false
        #endif
    }

    @ViewBuilder static var activityGallery: some View {
        #if DEBUG
        AgentActivityGallery(isLargeText: UIDemo.Scene.fromLaunchArguments(DebugLaunch.arguments) == .agentActivityLarge)
        #endif
    }

    #if DEBUG
    static func liveProgressStage(_ args: [String]) -> AgentLiveProgressDemo.Stage? { AgentLiveProgressDemo.stage(from: args) }
    static func liveProgressDemo(_ stage: AgentLiveProgressDemo.Stage) -> some View { AgentLiveProgressDemo(stage: stage) }
    #else
    static func liveProgressStage(_ args: [String]) -> Int? { nil }
    static func liveProgressDemo(_ stage: Int) -> some View { EmptyView() }
    #endif

    /// Scripted spike/Gate 0 launches (DEBUG only; a release build always opens the app).
    static func isLabLaunch(_ args: [String]) -> Bool {
        #if DEBUG
        RunConfig.fromLaunchArguments(args) != nil || args.contains("-gate0")
        #else
        false
        #endif
    }
}

/// Remembers the last-picked sample/target/cache so a cold→warm pair is two relaunches.
struct RunChoiceStore {
    let defaults: UserDefaults
    static let key = "runConfig"

    func load() -> RunConfig {
        let saved = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(RunConfig.self, from: $0) }
        return Self.forThisPlatform(saved ?? RunConfig())
    }

    func save(_ config: RunConfig) {
        if let data = try? JSONEncoder().encode(config) { defaults.set(data, forKey: Self.key) }
    }

    /// Monotonic guest build number (CFBundleVersion, `.b<N>` suffix, IPA name).
    func nextBuildNumber() -> Int {
        let next = defaults.integer(forKey: "guestBuildNumber") + 1
        defaults.set(next, forKey: "guestBuildNumber")
        return next
    }

    /// On a device only `-target ios` is meaningful (the bundle ships only the iphoneos slice).
    static func forThisPlatform(_ config: RunConfig) -> RunConfig {
        #if targetEnvironment(simulator)
        return config
        #else
        var c = config
        c.target = .ios
        return c
        #endif
    }
}

@MainActor
final class RunModel: ObservableObject {
    enum Phase { case ready, running }

    @Published var config: RunConfig { didSet { store.save(config) } }
    @Published var log = ""
    @Published var phase = Phase.ready
    @Published var resultURL: URL?
    /// Built on tap, not at run end.
    @Published var runsArchiveURL: URL?
    @Published var isSharingRuns = false

    private let runner: Runner
    private let exporter: RunsExporter
    private let store: RunChoiceStore

    init(runner: Runner = .live(), store: RunChoiceStore = RunChoiceStore(defaults: .standard)) {
        self.runner = runner
        self.exporter = .live(documents: runner.documents)
        self.store = store
        self.config = store.load()
    }

    /// Repeat runs in one process are allowed (Gate 0); note result.json's ledger peak is
    /// process-lifetime, so use footprintAfterBytes for per-run comparisons.
    func start(_ config: RunConfig, exitWhenDone: Bool = false) {
        guard phase == .ready else { return }
        phase = .running
        log = "run \(config.sample.rawValue) target=\(config.target.rawValue) cache=\(config.cache.rawValue)\n"
        let runner = self.runner
        let buildNumber = store.nextBuildNumber()
        Thread.detachNewThread { [weak self] in
            let result = runner.run(config, buildNumber: buildNumber) { line in
                Task { @MainActor in self?.log += line + "\n" }
            }
            Task { @MainActor in
                guard let self else { return }
                self.log += result.succeeded ? "OK: \(result.outputBytes ?? 0) bytes\n" : "FAILED (see log.txt)\n"
                let runDirectory = URL(fileURLWithPath: result.runDirectory)
                self.resultURL = runDirectory.appendingPathComponent("result.json")
                self.phase = .ready
                if exitWhenDone { exit(0) }
            }
        }
    }

    func runSpawnProbe() {
        let result = SpawnProbe.run()
        log += "spawn probe: rc=\(result.spawnReturn) \(result.spawnErrno) child=\(result.childExitStatus.map(String.init) ?? "-")\n"
    }

    /// Gate 0: N compiles of the macros sample in this process; see Gate0.swift.
    func startGate0(_ gate0: Gate0, exitWhenDone: Bool = false) {
        guard phase == .ready else { return }
        phase = .running
        log = "gate0 \(gate0.count)x macros target=\(gate0.target.rawValue)\n"
        Thread.detachNewThread { [weak self] in
            _ = gate0.run { line in
                Task { @MainActor in self?.log += line + "\n" }
            }
            Task { @MainActor in
                self?.phase = .ready
                if exitWhenDone { exit(0) }
            }
        }
    }

    func shareAllRuns() {
        do {
            runsArchiveURL = try exporter.makeArchive()
            isSharingRuns = true
        } catch RunsExporter.ExportError.noRuns {
            log += "no runs to share yet\n"
        } catch {
            log += "export failed: \(error)\n"
        }
    }
}

struct ContentView: View {
    /// Set when presented as the Lab from the editor; shows a Done button.
    var onDone: (() -> Void)?
    @StateObject private var model = RunModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Form {
                Section("Runestone (stage 3 lab)") {
                    RunestoneLabView().frame(height: 220)
                }
                Section("Compile") {
                    Picker("Sample", selection: $model.config.sample) {
                        ForEach(RunConfig.Sample.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    #if targetEnvironment(simulator)
                    Picker("Target", selection: $model.config.target) {
                        ForEach(RunConfig.Target.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    #else
                    LabeledContent("Target", value: RunConfig.Target.ios.rawValue)
                    #endif
                    Picker("Module cache", selection: $model.config.cache) {
                        ForEach(RunConfig.Cache.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    Toggle("Per-build bundle ID (.b<N>)", isOn: Binding(
                        get: { model.config.bundleIdMode == .perBuild },
                        set: { model.config.bundleIdMode = $0 ? .perBuild : .fixed }))
                    runButton
                    Button("Gate 0: 10× macros") {
                        model.startGate0(Gate0(runner: .live(), target: model.config.target, count: Gate0.defaultRuns))
                    }
                    Button("Spawn probe") { model.runSpawnProbe() }
                }
                .disabled(model.phase != .ready)
                Section("Results") {
                    if let url = model.resultURL { ShareLink("Share result.json", item: url) }
                    Button("Share all runs (.zip)") { model.shareAllRuns() }
                }
                Section("Log") {
                    Text(model.log).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                }
            }
            .navigationTitle("Appwright")
            .toolbar {
                if let onDone {
                    ToolbarItem(placement: .confirmationAction) { Button("Done", action: onDone) }
                }
            }
        }
        .sheet(isPresented: $model.isSharingRuns) {
            if let url = model.runsArchiveURL {
                ActivitySheet(items: [url]) { _, _, _ in model.isSharingRuns = false }
            }
        }
        .task {
            Gate0.incompleteRunMessages(documents: Runner.live().documents).forEach { model.log += $0 + "\n" }
            #if DEBUG
            if let gate0 = Gate0.fromLaunchArguments(DebugLaunch.arguments, runner: .live()) {
                model.startGate0(gate0, exitWhenDone: true)
            } else if let config = RunConfig.fromLaunchArguments(DebugLaunch.arguments) {
                model.config = config
                // -stay keeps the app open afterwards (shows the post-run UI state).
                model.start(config, exitWhenDone: !DebugLaunch.arguments.contains("-stay"))
            }
            #endif
        }
    }

    @ViewBuilder private var runButton: some View {
        switch model.phase {
        case .ready:
            Button("Compile + link") { model.start(model.config) }
        case .running:
            Button("Running…") {}.disabled(true)
        }
    }
}
