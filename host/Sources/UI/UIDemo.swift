import EditRunKit
import Foundation
import UIKit
import SwiftUI
import os

/// Screenshot harness: `-ui-demo list|editor|error|status` seeds a scratch store
/// (`Documents/UIDemo/Projects`, wiped each launch) and scripts the editor into that state
/// through the same model APIs the UI uses. Never touches the real project store.
struct UIDemo: ScriptedScenario {
    enum Scene: String, CaseIterable {
        case list, editor, error, status
        /// Agent screens, replayed from a ScriptedBackend (see `AgentDemo`).
        case agentPrompt = "agent-prompt"
        case agentRunning = "agent-running"
        case agentSuccess = "agent-success"
        case agentFailed = "agent-failed"
        case agentNeedsKey = "agent-needskey"
        /// Eval screen: the spend confirmation, a run in progress (2nd app hangs), and the finished summary.
        case agentEval = "agent-eval"
        case agentEvalRunning = "agent-eval-running"
        case agentEvalSummary = "agent-eval-summary"
        /// The intro with its "Run the Eval?" confirmation open.
        case agentEvalConfirm = "agent-eval-confirm"
        /// Budget of $10 crossed after the third run: "Stopped at Budget" with the rest skipped.
        case agentEvalCapped = "agent-eval-capped"
        /// The finished eval with the Export Results share sheet open.
        case agentEvalExport = "agent-eval-export"
        /// The chat sheet on the Weather Card project (see `AgentChatDemo`): no thread yet, a follow-up in
        /// progress, two finished requests, a long chat (banner), a follow-up that never compiles, a damaged thread.
        case agentChatEmpty = "agent-chat-empty"
        /// The empty chat with its model list pushed, and the same after a pick (the header names the picked model).
        case agentChatModelPicker = "agent-chat-model-picker"
        case agentChatModelPicked = "agent-chat-model-picked"
        case agentChatRunning = "agent-chat-running"
        /// A running request on an install that can't register background tasks: the composer says to keep the app open.
        case agentChatBackgroundOff = "agent-chat-background-off"
        /// A follow-up whose file writes stream in slowly for half a minute over two earlier requests: for checking that
        /// the feed stops following the bottom when you scroll up.
        case agentChatStreaming = "agent-chat-streaming"
        /// A follow-up the user added to while the agent works: two messages waiting under the live request
        /// ("Sends at the next step"), and one already delivered, shown in the log between the tool rows.
        case agentChatSteerQueued = "agent-chat-steer-queued"
        case agentChatSteerDelivered = "agent-chat-steer-delivered"
        case agentChatHistory = "agent-chat-history"
        case agentChatBanner = "agent-chat-banner"
        case agentChatFailed = "agent-chat-failed"
        /// A request that ran past the context window: the card says so and offers New Chat.
        case agentChatContextFull = "agent-chat-context-full"
        case agentChatUnusable = "agent-chat-unusable"
        /// A first request the app was killed in the middle of (the s14 device thread): its prompt, what it had done so
        /// far and Continue.
        case agentChatInterrupted = "agent-chat-interrupted"
        /// A request that failed on an API error, with Retry on its card.
        case agentChatRetry = "agent-chat-retry"
        /// A question the agent answered in text (Markdown reply, "Answer" card), and a build whose summary shows as its reply.
        case agentChatAnswer = "agent-chat-answer"
        case agentChatBuiltReply = "agent-chat-built-reply"
        /// A finished request with a saved review: three findings (Review again, Fix these), or "No problems found".
        case agentChatReviewFindings = "agent-chat-review-findings"
        case agentChatReviewClean = "agent-chat-review-clean"
        /// The chat header's cost total when one request has no known cost ("≥ $0.06"), and when the total is under a cent.
        /// Priced is `agent-chat-history`, live is `agent-chat-running`.
        case agentChatCostPartial = "agent-chat-cost-partial"
        case agentChatCostTiny = "agent-chat-cost-tiny"
        /// The chat sheet with its Chats list open: the current chat plus four earlier ones. The rename and delete
        /// scenes open those panels on the first earlier chat; `agent-newchat-confirm` shows the New Chat confirmation.
        case agentChats = "agent-chats"
        case agentChatsRename = "agent-chats-rename"
        case agentChatsDelete = "agent-chats-delete"
        case agentNewChatConfirm = "agent-newchat-confirm"
        /// The chat log of a request that wrote a data file, downloaded a picture and had one download refused.
        case agentChatAssets = "agent-chat-assets"
        /// The chat log of a request whose run took a screenshot (thumbnail on the run row) and one that came back blank.
        case agentChatScreenshot = "agent-chat-screenshot"
        /// P-11: run rows that drove the app (see `UIDemo+Steps.swift`).
        case agentSteps = "agent-chat-steps"
        case agentStepsFailed = "agent-chat-steps-failed"
        case agentRunHang = "agent-chat-run-hang"
        /// The chat sheet's composer with two files attached and one refused, caption showing; `-seen` after a send
        /// carried files, so no caption. The Assets sheet with files in both its sections.
        case agentChatAttachments = "agent-chat-attachments"
        case agentChatAttachmentsSeen = "agent-chat-attachments-seen"
        case agentChatAttachmentsPasted = "agent-chat-attachments-pasted"
        case assetsAttachments = "assets-attachments"
        /// The Packages sheet (see `PackagesDemo`): nothing added, a list, an add in progress, and an add that failed.
        case packagesEmpty = "packages-empty"
        case packagesList = "packages-list"
        case packagesAdding = "packages-adding"
        case packagesError = "packages-error"
        /// The chat log of a request that searched the web and read pages (one read refused).
        case agentChatWeb = "agent-chat-web"
        /// The editor with the Assets sheet open: a picture, a JSON deck, a sound and a font-less text file.
        case assets
        /// The Assets sheet with its folders open; the folder menu's actions can't be opened from a launch argument, so
        /// `assets-folder-menu` opens the same expanded sheet for a real long-press (see `scripts/sim-assets-folders-screens.sh`);
        /// `assets-move` opens the Move to… picker for Sounds/click.caf, and `assets-delete-folder` the non-empty folder confirmation.
        case assetsExpanded = "assets-expanded"
        case assetsFolderMenu = "assets-folder-menu"
        case assetsMove = "assets-move"
        case assetsDeleteFolder = "assets-delete-folder"
        /// The chat sheet with a request paused on two questions (one answered, one left to the agent).
        case agentAsk = "agent-ask"
        /// Questions already waiting, sheet requested at medium height: it must open at full height.
        case agentAskArrives = "agent-ask-arrives"
        /// The chat sheet with a request waiting on the approval card for a local-network domain.
        case agentNetworkAsk = "agent-network-ask"
        /// The editor with the Network Access sheet open: three approved domains, two of them local.
        case networkAccess = "network-access"
        /// The editor with the Notes sheet open: filled, empty, and locked while the agent runs.
        case projectNotes = "project-notes"
        case projectNotesEmpty = "project-notes-empty"
        case projectNotesLocked = "project-notes-locked"
        /// The editor with the Build Settings sheet open: the defaults, and Swift 6 with two flags and a rejected flag name.
        case buildSettings = "build-settings"
        case buildSettingsSwift6 = "build-settings-swift6"
        /// Build Settings for a project on iOS 27.3, which isn't installed (a fake second SDK; see SettingsDemoScenario.sdkSetup).
        case buildSettingsSDK = "build-settings-sdk"
        /// The editor with the Checkpoints sheet open: agent, saved and before-restore checkpoints; and locked.
        case checkpoints = "checkpoints"
        case checkpointsLocked = "checkpoints-locked"
        case checkpointsEmpty = "checkpoints-empty"
        /// The editor with the Notifications sheet open (P-12): scheduled notifications, and none.
        case notificationsList = "notifications-list"
        case notificationsEmpty = "notifications-empty"
        /// The Projects tab with the New Project sheet open and the List template selected.
        case templatePicker = "template-picker"
        /// The Apps tab: five installed apps with one running, none installed, and the Edit icon sheet.
        case appsGrid = "apps-grid"
        case appsEmpty = "apps-empty"
        case editIcon = "edit-icon"
        /// The Apps tab with the Add to Home Screen sheet open for the first app (light, dark and AX5 via simctl).
        case addToHome = "add-to-home"
        /// The Apps tab with the export sheet open for the first app: idle, exporting, and a failure.
        case exportSheet = "export-sheet"
        case exportSheetProgress = "export-sheet-progress"
        case exportSheetError = "export-sheet-error"
        case exportSheetReady = "export-sheet-ready"
        /// The ready sheet with AltStore detected as the installing store.
        case exportSheetAltStore = "export-sheet-altstore"
        /// The running app's run bar (Back, Stop, Rebuild, Screenshot for agent) over a Weather Card guest, and the same
        /// with the capture error under it (the guest never answers).
        case guestCapsule = "guest-capsule"
        case guestCapsuleError = "guest-capsule-error"
        /// The chat sheet as it opens after the run bar's screenshot: one Screenshot.png chip in the composer, nothing sent.
        case agentChatShotDraft = "agent-chat-shot-draft"
        /// The editor of a project whose app is running (launched from the Apps tab): Run has turned into Stop.
        case editorAppRunning = "editor-app-running"
        /// The editor after the app crashed on launch: the notice with its reason and Show log button, and the log sheet.
        case crashNotice = "crash-notice"
        case crashLog = "crash-log"
        /// The Projects list with a chat request running on Weather Card (the agent accessory), and with questions waiting.
        case agentAccessory = "agent-accessory"
        case agentAccessoryAsk = "agent-accessory-ask"
        /// The agent checking the app (banner, countdown, scrim), and the Done hand-over after a healthy final check,
        /// over a Weather Card guest (see `AgentCheckDemo`).
        case agentCheck = "agent-check"
        case agentCheckDone = "agent-check-done"
        /// P-11: the banner while the agent drives the app through its steps ("Checking step 2 of 5").
        case agentCheckDriving = "agent-check-driving"
        /// The chat sheet after a check that closed the app: "Check finished" and "Check found a problem".
        case agentCheckToast = "agent-check-toast"
        case agentCheckToastProblem = "agent-check-toast-problem"
        /// The live request at three moments, drawn by the production log views (see `AgentLiveProgressDemo`).
        case agentLiveWriting = "agent-live-writing"
        case agentLiveError = "agent-live-error"
        case agentLiveFixed = "agent-live-fixed"
        /// The fix typed as an `edit_file`: the live card reads "Editing ContentView.swift".
        case agentLiveEditing = "agent-live-editing"
        /// The agent's Live Activity layouts in mock lock-screen and Dynamic Island frames (see `AgentActivityGallery`).
        case agentActivity = "agent-activity"
        /// The same at an accessibility text size, with each lock-screen card's height against the system's cap.
        case agentActivityLarge = "agent-activity-large"

        /// Import (see `ImportDemo`): the + menu, the GitHub sheet empty and after a failed fetch, the bundle ID
        /// collision alert, and the report after a best-effort import.
        case importMenu = "import-menu"
        case importGitHub = "import-github"
        case importGitHubError = "import-github-error"
        case importCollision = "import-collision"
        /// The collision alert again after Replace was refused because the project's agent is busy.
        case importRefused = "import-refused"
        case importReport = "import-report"

        var isImport: Bool { rawValue.hasPrefix("import-") }
        var isEval: Bool { [.agentEval, .agentEvalConfirm, .agentEvalRunning, .agentEvalSummary, .agentEvalCapped, .agentEvalExport].contains(self) }
        var isChatHistoryScene: Bool { [.agentChats, .agentChatsRename, .agentChatsDelete, .agentNewChatConfirm].contains(self) }
        var isChat: Bool {
            rawValue.hasPrefix("agent-chat-") || self == .agentAsk || self == .agentAskArrives || self == .agentNetworkAsk
                || isChatHistoryScene || isCheckToast
        }
        var isAgentCheck: Bool { self == .agentCheck || self == .agentCheckDone || self == .agentCheckDriving }
        var isCheckToast: Bool { self == .agentCheckToast || self == .agentCheckToastProblem }
        var isCrash: Bool { self == .crashNotice || self == .crashLog }
        var isGuestCapsule: Bool { self == .guestCapsule || self == .guestCapsuleError }
        var isApps: Bool { [.appsGrid, .appsEmpty, .editIcon, .addToHome, .exportSheet, .exportSheetProgress, .exportSheetError, .exportSheetReady, .exportSheetAltStore, .editorAppRunning].contains(self) || isAgentCheck || isGuestCapsule }
        var isAssetFolders: Bool { [.assetsExpanded, .assetsFolderMenu, .assetsMove, .assetsDeleteFolder].contains(self) }
        var isAccessory: Bool { self == .agentAccessory || self == .agentAccessoryAsk }
        var agentScript: AgentDemo.Script? {
            switch self {
            case .agentPrompt, .agentRunning: .running
            case .agentSuccess: .success
            case .agentFailed: .failed
            case .agentNeedsKey: .needsKey
            case .agentEval, .agentEvalConfirm, .agentEvalRunning, .agentEvalSummary, .agentEvalCapped, .agentEvalExport: .success
            case .agentChatRunning, .agentChatBackgroundOff, .agentAccessory: .chatRunning
            case .agentChatSteerQueued: .chatSteerQueued
            case .agentChatSteerDelivered: .chatSteerDelivered
            case .agentChatStreaming: .chatStreaming
            case .agentAccessoryAsk: .running
            case .agentChatFailed: .chatFailed
            case .agentChatContextFull: .chatContextFull
            case .agentChatEmpty, .agentChatModelPicker, .agentChatModelPicked, .agentChatHistory, .agentChatBanner, .agentChatUnusable, .agentAsk, .agentAskArrives, .agentNetworkAsk, .agentChatAssets, .agentChatScreenshot, .agentChatWeb,
                 .agentChatAttachments, .agentChatAttachmentsSeen, .agentChatAttachmentsPasted, .agentChatShotDraft, .agentChatInterrupted, .agentChatRetry, .agentChatAnswer, .agentChatBuiltReply, .agentChatReviewFindings, .agentChatReviewClean, .agentChatCostPartial, .agentChatCostTiny, .agentChats, .agentChatsRename, .agentChatsDelete, .agentNewChatConfirm,
                 .agentCheckToast, .agentCheckToastProblem: .running
            case .agentSteps, .agentStepsFailed, .agentRunHang: .running
            default: nil
            }
        }

        /// A dummy key is "saved" so the agent screens open instead of Settings. It never reaches a network call.
        var hasDemoKey: Bool { agentScript != nil }

        /// The model scenes list models from two providers, so the picker shows what a real one would.
        var isModelScene: Bool { self == .agentChatModelPicker || self == .agentChatModelPicked }
        var demoProviderKeys: [ModelProvider: String] { isModelScene ? [.openai: "demo-openai-key"] : [:] }
        var demoModels: [ModelProvider: [AgentModel]] {
            guard isModelScene else { return [:] }
            return [.anthropic: [DemoModelID.opus, DemoModelID.sonnet, DemoModelID.haiku].map(DemoModelID.anthropic),
                    .openai: [ModelMetadataTable.resolve(provider: .openai, id: "gpt-5.5")]]
        }

        /// A dummy Brave Search key is "saved" (in memory only) so the search section shows its saved state.
        var hasDemoSearchKey: Bool { self == .agentChatWeb }

        static func fromLaunchArguments(_ args: [String]) -> Scene? {
            guard let i = args.firstIndex(of: "-ui-demo"), i + 1 < args.count else { return nil }
            return Scene(rawValue: args[i + 1])
        }
    }

    /// `-ui-demo-scroll-bottom`: scroll views that opt in start at their end, so a screenshot shows where content stops.
    /// Only honoured together with `-ui-demo <scene>`.
    static func startsScrolledToBottom(_ args: [String]) -> Bool {
        Scene.fromLaunchArguments(args) != nil && args.contains("-ui-demo-scroll-bottom")
    }

    let scene: Scene
    let openProjectID: UUID?
    /// `-sdk-missing`: the editor scene shows the project without the iOS SDK, so it never builds.
    var isSDKMissing = DebugLaunch.contains("-sdk-missing") || DebugLaunch.contains("-missing-sdk-project")
    /// Apps scenes: the installed app shown as running.
    var runningApp: (projectID: UUID, bundleId: String)?
    /// Accessory scenes: the project whose chat runs with the project closed.
    var accessoryProjectID: UUID?
    var importDemo: ImportDemo?
    var backgroundChat: (projectID: UUID, prompt: String?)? {
        guard let accessoryProjectID else { return nil }
        return (accessoryProjectID, scene == .agentAccessory ? AgentChatDemo.followUp : nil)
    }
    var initialTab: RootTab? { scene.isApps ? .apps : nil }
    var editsFirstAppIcon: Bool { scene == .editIcon }
    var opensAddToHomeScreen: Bool { scene == .addToHome }
    var exportDemo: ExportDemo? {
        switch scene {
        case .exportSheet: .idle
        case .exportSheetProgress: .exporting
        case .exportSheetError: .failed
        case .exportSheetReady, .exportSheetAltStore: .ready
        default: nil
        }
    }
    var exportStore: SigningStore? { scene == .exportSheetAltStore ? .altStore : nil }
    var opensRunningProject: Bool { scene == .editorAppRunning }
    var opensCrashLog: Bool { scene == .crashLog }
    var opensAssets: Bool { scene == .assets || scene == .assetsAttachments || scene.isAssetFolders }
    /// The label an iPhone on this OS version would show; the simulator's own says "(Simulator)".
    var minimumOSLabelOverride: String? {
        guard opensBuildSettings else { return nil }
        return GuestTarget.resolve(platform: .device, deviceOS: ProcessInfo.processInfo.operatingSystemVersion, sdkVersion: nil).label
    }
    var opensNetworkAccess: Bool { scene == .networkAccess }
    var opensNotes: Bool { [.projectNotes, .projectNotesEmpty, .projectNotesLocked].contains(scene) }
    var opensBuildSettings: Bool { scene == .buildSettings || scene == .buildSettingsSwift6 || scene == .buildSettingsSDK }
    var buildSettingsFlagDraft: String { scene == .buildSettingsSwift6 ? "1BAD" : "" }
    var opensCheckpoints: Bool { [.checkpoints, .checkpointsLocked, .checkpointsEmpty].contains(scene) }
    var locksProjectTools: Bool { scene == .projectNotesLocked || scene == .checkpointsLocked }
    var notificationsDemo: NotificationsDemo? {
        switch scene {
        case .notificationsList: .list
        case .notificationsEmpty: .empty
        default: nil
        }
    }
    var opensTemplatePicker: Bool { scene == .templatePicker }
    var picksTemplate: ProjectTemplate? { scene == .templatePicker ? .list : nil }
    var packagesDemo: PackagesDemo? {
        switch scene {
        case .packagesEmpty: .empty
        case .packagesList: .list
        case .packagesAdding: .adding
        case .packagesError: .error
        default: nil
        }
    }
    var agentDemo: AgentDemoStart? {
        guard scene.agentScript != nil, !scene.isChat, !scene.isAccessory else { return nil }
        if scene.isEval {
            return .eval(autostart: scene != .agentEval && scene != .agentEvalConfirm, budgetUSD: scene == .agentEvalCapped ? 10 : nil,
                         opensExport: scene == .agentEvalExport, confirms: scene == .agentEvalConfirm)
        }
        return scene == .agentPrompt ? .promptSheet(AgentDemo.prompt) : .run(AgentDemo.prompt)
    }

    var agentChat: AgentChatDemo? {
        switch scene {
        case .agentChatEmpty, .agentChatModelPicker, .agentChatModelPicked, .agentChatUnusable: AgentChatDemo(prompt: nil)
        case .agentChatRunning, .agentChatBackgroundOff: AgentChatDemo(prompt: AgentChatDemo.followUp, large: true)
        case .agentChatStreaming: AgentChatDemo(prompt: AgentChatDemo.followUp, large: true)
        case .agentChatSteerQueued:
            AgentChatDemo(prompt: AgentChatDemo.followUp, large: true, steers: AgentChatDemo.queuedSteers, steersFromTurn: 2)
        case .agentChatSteerDelivered:
            AgentChatDemo(prompt: AgentChatDemo.followUp, large: true, steers: AgentChatDemo.deliveredSteers, steersFromTurn: 1)
        case .agentChatHistory, .agentChatBanner, .agentChatAssets, .agentChatScreenshot, .agentChatWeb, .agentChatAttachments, .agentChatAttachmentsSeen, .agentChatAttachmentsPasted, .agentChatShotDraft,
             .agentChatInterrupted, .agentChatRetry, .agentChatAnswer, .agentChatBuiltReply, .agentChatReviewFindings, .agentChatReviewClean, .agentChatCostPartial, .agentChatCostTiny, .agentCheckToast,
             .agentCheckToastProblem:
            AgentChatDemo(prompt: nil, large: true)
        case .agentChatFailed: AgentChatDemo(prompt: "Make the high temperature stand out", large: true)
        case .agentChatContextFull: AgentChatDemo(prompt: "Add a radar map under the forecast", large: true)
        case .agentSteps, .agentStepsFailed, .agentRunHang: AgentChatDemo(prompt: nil, large: true)
        case .agentAsk: AgentChatDemo(prompt: nil, large: true, presetsAnswers: true)
        case .agentAskArrives: AgentChatDemo(prompt: nil)
        case .agentNetworkAsk: AgentChatDemo(prompt: nil, large: true)
        case .agentChats, .agentChatsRename, .agentChatsDelete, .agentNewChatConfirm: AgentChatDemo(prompt: nil, large: true)
        default: nil
        }
    }

    /// The crash the stub builder reports in the crash scenes: a Swift trap, as an agent's force-unwrap would give.
    nonisolated static let demoCrash = GuestCrashReport(
        kind: .signal, signal: 5, name: "SIGTRAP", reason: "Fatal error: Unexpectedly found nil while unwrapping an Optional value",
        faultAddress: "0x1f8a3c4d0",
        frames: [
            "0   WeatherCard   0x0000000104c2a1f4 ContentView.body.getter + 484",
            "1   SwiftUI       0x00000001a3f0e8c0 ViewGraph.updateOutputs() + 312",
            "2   SwiftUI       0x00000001a3e91b28 GraphHost.runTransaction() + 180",
            "3   WeatherCard   0x0000000104c29f00 main + 60",
            "4   dyld          0x00000001a1bd9d54 start + 6732",
        ],
        logTail: "booting WeatherCard\nloading forecast for Lisbon\nWeatherCard/ContentView.swift:9: Fatal error: Unexpectedly found nil while unwrapping an Optional value",
        logTruncated: false)

    /// Scratch install root, paired with the scratch project store: the demo's apps never share `Documents/Applications`
    /// with the real project store, so a normal orphan sweep can't see (or remove) them, and the demo never sweeps.
    static var installRoot: URL { URL.documentsDirectory.appendingPathComponent("UIDemo", isDirectory: true) }
    static var projectsRoot: URL { installRoot.appendingPathComponent("Projects", isDirectory: true) }

    /// The demo's project store. Projects get the same IDs on every launch (`10000000-…`, `20000000-…`, in creation
    /// order), so a script can address one by `appwright://run/<id>` before the app is up.
    static func projectStore() -> ProjectStore {
        let counter = IDCounter()
        return ProjectStore(root: projectsRoot, makeUUID: { counter.next() })
    }

    private final class IDCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func next() -> UUID {
            lock.lock(); defer { lock.unlock() }
            count += 1
            return UUID(uuidString: String(format: "%X0000000-0000-4000-8000-%012X", count, count))!
        }
    }

    /// Pause so the editor lays out before scripted taps (screenshot harness only).
    static let settle: Duration = .milliseconds(700)

    @MainActor
    static func seed(_ scene: Scene, store: ProjectStore) -> UIDemo {
        try? FileManager.default.removeItem(at: store.root)
        try? FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        if scene.isApps {
            Logger(subsystem: "studio.blackpaw.appwright", category: "ui-demo").notice("seed \(scene.rawValue)")
            return seedApps(scene, store: store)
        }
        let now = Date()
        // The two that built show their app's own icon in the list; the others keep the Swift tile.
        let seeds: [(name: String, contentView: String?, last: LastBuild?, installedIcon: AppIcon?)] = [
            ("Weather Card", weatherCard, LastBuild(succeeded: true, finishedAt: now.addingTimeInterval(-240), summary: "Succeeded"),
             AppIcon(symbol: "cloud.sun.fill", tint: .blue)),
            ("Counter", nil, LastBuild(succeeded: false, finishedAt: now.addingTimeInterval(-1_500), summary: "1 error"), nil),
            ("Hello World", nil, LastBuild(succeeded: true, finishedAt: now.addingTimeInterval(-9_000), summary: "Succeeded"),
             AppIcon(symbol: "hand.wave.fill", tint: .yellow)),
            ("Tip Calculator", nil, nil, nil),
        ]
        let installer = resetInstallRoot()
        var openID: UUID?
        for (index, seed) in seeds.enumerated() {
            guard let project = try? store.create(name: seed.name) else { continue }
            if let contents = seed.contentView { try? store.write(file: "ContentView.swift", contents: contents, in: project.id) }
            if let last = seed.last { try? store.saveLastBuild(last, for: project.id) }
            if let icon = seed.installedIcon, let iconned = try? store.setIcon(project.id, icon) {
                installFake(bundleId: iconned.bundleID, executable: "DemoApp\(index)", installer: installer)
            }
            if seed.contentView != nil { openID = project.id }
        }
        let opensEditor = !scene.isApps && !scene.isImport && scene != .list && scene != .templatePicker
            && (scene.agentScript == nil || scene.isChat)
        if scene == .assets || scene == .assetsAttachments || scene.isAssetFolders, let openID {
            seedAssets(store: store, projectID: openID)
        }
        if scene == .assets || scene.isAssetFolders, let openID { seedAssetFolders(store: store, projectID: openID) }
        if scene == .assetsAttachments, let openID { seedAttachments(store: store, projectID: openID) }
        if scene == .networkAccess, let openID { seedDomains(store: store, projectID: openID) }
        if scene == .buildSettingsSwift6, let openID {
            _ = try? store.setBuildSettings(openID, BuildSettings(swiftMode: .six, customFlags: ["SHOW_DEBUG_MENU", "BETA_FEATURES"]))
        }
        if scene == .buildSettingsSDK, let openID {
            _ = try? store.setBuildSettings(openID, BuildSettings.default.withSDKVersion("27.3"))
        }
        if scene == .projectNotes || scene == .projectNotesLocked, let openID { seedNotes(store: store, projectID: openID) }
        if scene == .checkpoints || scene == .checkpointsLocked, let openID { seedCheckpoints(store: store, projectID: openID) }
        if scene.isChat || scene.isAccessory, let openID { seedChat(scene, store: store, projectID: openID) }
        var demo = UIDemo(scene: scene, openProjectID: opensEditor ? openID : nil)
        if scene.isAccessory { demo.accessoryProjectID = openID }
        if scene.isImport { demo.importDemo = importDemo(scene, store: store) }
        return demo
    }

    /// Five apps, most recently launched first, each with its own icon and a fake installed bundle in the demo's
    /// install root. `apps-empty` keeps the projects but installs nothing.
    @MainActor
    private static func seedApps(_ scene: Scene, store: ProjectStore) -> UIDemo {
        let installer = resetInstallRoot()
        let apps: [(name: String, icon: AppIcon)] = [
            ("Weather Card", AppIcon(symbol: "cloud.sun.fill", tint: .blue)),
            ("Counter", AppIcon(symbol: "plus.circle.fill", tint: .orange)),
            ("Hello World", AppIcon(symbol: "hand.wave.fill", tint: .yellow)),
            ("Tip Calculator", AppIcon(symbol: "percent", tint: .green)),
            ("Habit Tracker", AppIcon(symbol: "checkmark.seal.fill", tint: .indigo)),
        ]
        var running: (projectID: UUID, bundleId: String)?
        for (index, app) in apps.enumerated() {
            guard let created = try? store.create(name: app.name),
                  let project = try? store.setIcon(created.id, app.icon) else { continue }
            if scene != .appsEmpty {
                installFake(bundleId: project.bundleID, executable: "DemoApp\(index)", installer: installer)
                try? store.saveLastLaunch(project.id, at: Date().addingTimeInterval(Double(-index) * 3_600))
            }
            if index == 0 {
                // The first app is Weather Card: its editor shows that app's code, not the new-project template.
                try? store.write(file: "ContentView.swift", contents: weatherCard, in: project.id)
                running = (project.id, project.bundleID)
            }
        }
        var demo = UIDemo(scene: scene, openProjectID: nil)
        demo.runningApp = scene == .appsGrid || scene == .editorAppRunning || scene.isAgentCheck || scene.isGuestCapsule ? running : nil
        return demo
    }

    /// Empties the demo's install root, so no app installed by an earlier scene shows up.
    private static func resetInstallRoot() -> GuestInstaller {
        for folder in ["Applications", "Data"] {
            try? FileManager.default.removeItem(at: installRoot.appendingPathComponent(folder))
        }
        return GuestInstaller(root: installRoot)
    }

    /// A minimal installed bundle: enough for `GuestInstaller.installed` to read it back.
    static func installFake(bundleId: String, executable: String, installer: GuestInstaller) {
        let fm = FileManager.default
        let app = fm.temporaryDirectory.appendingPathComponent("ui-demo-\(UUID().uuidString)/\(executable).app")
        defer { try? fm.removeItem(at: app.deletingLastPathComponent()) }
        let info: [String: Any] = ["CFBundleExecutable": executable, "CFBundleIdentifier": bundleId, "CFBundleVersion": "1"]
        guard (try? fm.createDirectory(at: app, withIntermediateDirectories: true)) != nil,
              let plist = try? PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0),
              (try? plist.write(to: app.appendingPathComponent("Info.plist"))) != nil,
              (try? Data("demo".utf8).write(to: app.appendingPathComponent(executable))) != nil else { return }
        _ = try? installer.install(app: app, bundleId: bundleId)
    }

    /// `apps-grid`: launch the first app on the stub runtime, then put it in the background, so its tile shows the
    /// running dot. Unstructured: the launch's cover takes the Apps tab off screen, which cancels the caller's task,
    /// and a cancelled task's sleeps return at once (the cover would be dismissed before it was ever shown).
    @MainActor
    func driveHome(launcher: GuestLauncher, reload: @escaping @MainActor () -> Void) async {
        let log = Logger(subsystem: "studio.blackpaw.appwright", category: "ui-demo")
        guard let runningApp else { log.notice("driveHome: no running app"); return }
        if scene.isAgentCheck {
            return await AgentCheckDemo.drive(scene, launcher: launcher, bundleId: runningApp.bundleId,
                                              projectID: runningApp.projectID)
        }
        if scene.isGuestCapsule {
            return await Self.driveGuestCapsule(scene, launcher: launcher, running: runningApp)
        }
        await Task { @MainActor in
            log.notice("driveHome: start \(runningApp.bundleId)")
            try? await Task.sleep(for: Self.settle)
            let record = await launcher.launchInstalled(bundleId: runningApp.bundleId, projectID: runningApp.projectID)
            log.notice("driveHome: launched \(record.outcome.rawValue) \(record.detail ?? "-") cover=\(launcher.isCoverOnScreen)")
            await Self.waitUntil { launcher.isCoverOnScreen }
            log.notice("driveHome: cover on screen=\(launcher.isCoverOnScreen)")
            try? await Task.sleep(for: Self.settle)
            launcher.back()
            log.notice("driveHome: back; showing=\(launcher.isShowingGuest)")
            await Self.waitUntil { !launcher.isCoverOnScreen }
            log.notice("driveHome: cover gone=\(!launcher.isCoverOnScreen)")
            try? await Task.sleep(for: Self.settle)
            reload()
        }.value
    }

    /// `guest-capsule`: the Weather Card guest up under the run bar, held there. `guest-capsule-error`: the guest never
    /// answers the screenshot button, so its capture error shows (and stays up for the capture). Unstructured, like
    /// `driveHome`: the cover takes the Apps tab off screen, which cancels the caller's task.
    @MainActor
    private static func driveGuestCapsule(_ scene: Scene, launcher: GuestLauncher,
                                          running: (projectID: UUID, bundleId: String)) async {
        let stub = launcher.runtime as? StubGuestRuntime
        stub?.content = { UIHostingController(rootView: DemoWeatherCard()) }
        stub?.answersShots = scene == .guestCapsule
        launcher.shotErrorLingers = .seconds(3_600)
        Task { @MainActor in
            try? await Task.sleep(for: settle)
            _ = await launcher.launchInstalled(bundleId: running.bundleId, projectID: running.projectID)
            await waitUntil { launcher.isCoverOnScreen }
            try? await Task.sleep(for: settle)
            if scene == .guestCapsuleError { await launcher.shootScreenForAgent() }
        }
    }

    /// Polls `condition` (up to 20 s) from the main actor.
    @MainActor
    static func waitUntil(_ condition: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(20)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// A picture, a JSON deck, a short sound and a Markdown note in the project's `Assets/`, all real files.
    @MainActor
    private static func seedAssets(store: ProjectStore, projectID: UUID) {
        let assets = store.assetStore(for: projectID)
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 160)).image { context in
            let colors = [UIColor.systemTeal.cgColor, UIColor.systemIndigo.cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 240, y: 160), options: [])
        }
        let deck = (1...40).map { #"{"front":"Card \#($0)","back":"Answer \#($0)"}"# }.joined(separator: ",")
        let samples = (0..<1_600).flatMap { i -> [UInt8] in
            let value = Int16(8_000 * sin(Double(i) * 2 * .pi * 440 / 8_000))
            return [UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8)]
        }
        let header = ["RIFF", "WAVE", "fmt "].map { Array($0.utf8) }
        func le(_ v: Int, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
        let wav = Data(header[0] + le(36 + samples.count, 4) + header[1] + header[2] + le(16, 4) + le(1, 2) + le(1, 2)
                       + le(8_000, 4) + le(16_000, 4) + le(2, 2) + le(16, 2) + Array("data".utf8) + le(samples.count, 4) + samples)
        try? assets.write(name: "photo.png", data: picture.pngData() ?? Data())
        try? assets.write(name: "cover.jpg", data: picture.jpegData(compressionQuality: 0.8) ?? Data())
        try? assets.write(name: "data.json", data: Data("[\(deck)]".utf8))
        try? assets.write(name: "beep.wav", data: wav)
        try? assets.write(name: "notes.md", data: Data("# Deck notes\n\nSources: public domain.\n".utf8))
    }

    /// Folders for the Assets sheet: a sound, a deck with an archive inside it, a string table and an empty folder.
    @MainActor
    private static func seedAssetFolders(store: ProjectStore, projectID: UUID) {
        let assets = store.assetStore(for: projectID)
        let click = (try? assets.read(name: "beep.wav", limit: 64 * 1024)) ?? Data()
        try? assets.write(name: "Sounds/click.caf", data: click)
        try? assets.write(name: "Sounds/chime.caf", data: click)
        try? assets.write(name: "Decks/deck.json", data: Data(#"[{"front":"Card 1","back":"Answer 1"}]"#.utf8))
        try? assets.write(name: "Decks/Archive/old-deck.json", data: Data("[]".utf8))
        try? assets.write(name: "fr.lproj/Localizable.strings", data: Data("\"greeting\" = \"Bonjour\";\n".utf8))
        try? assets.createFolder("Images")
    }

    /// The domains the Network Access sheet lists: a comic server on the LAN, a weather API and a bare LAN address.
    @MainActor
    private static func seedDomains(store: ProjectStore, projectID: UUID) {
        for domain in AgentChatDemo.approvedDomains { _ = try? store.approveDomain(domain, in: projectID) }
    }

    /// Notes as the agent would keep them for the Weather Card project.
    static let demoNotes = """
    # Weather Card
    Purpose: a one-screen card showing today's temperature, conditions and a short forecast.

    Decisions
    - Fahrenheit by default; a toggle in the corner switches to Celsius.
    - Weather comes from the bundled sample data; no network yet.
    - The user wants large, high-contrast numbers.

    Data model: Forecast(day, high, low, symbol).
    """

    @MainActor
    private static func seedNotes(store: ProjectStore, projectID: UUID) {
        try? ProjectNotes(projectDir: store.directory(projectID)).write(demoNotes)
    }

    /// Four checkpoints of every kind, spread over two days, with the current ContentView differing from the older ones.
    @MainActor
    private static func seedCheckpoints(store: ProjectStore, projectID: UUID) {
        let now = Date()
        let fixture: [(CheckpointKind, String, TimeInterval)] = [
            (.agent, "Add a Celsius toggle in the corner", -26 * 3600),
            (.manual, "Before the redesign", -20 * 3600),
            (.agent, "Make the numbers larger and higher contrast", -3 * 3600),
            (.beforeRestore, "Before restoring 'Before the redesign'", -2 * 3600),
        ]
        for (index, entry) in fixture.enumerated() {
            let snapshots = AgentSnapshotStore(store: store, projectID: projectID, now: { now.addingTimeInterval(entry.2) })
            _ = try? snapshots.take(n: index, kind: entry.0, label: entry.1)
            if index == 1 {
                try? store.write(file: "ContentView.swift", contents: "import SwiftUI\n\nstruct ContentView: View {\n    var body: some View { Text(\"Weather\") }\n}\n", in: projectID)
            }
        }
    }

    @MainActor
    private static func seedChat(_ scene: Scene, store: ProjectStore, projectID: UUID) {
        switch scene {
        case .agentChatRunning, .agentChatBackgroundOff, .agentChatFailed, .agentChatContextFull, .agentAccessory, .agentChatSteerQueued, .agentChatSteerDelivered:
            AgentChatDemo.seedThread(store: store, projectID: projectID, requests: 1, contextTokens: 24_600)
        case .agentChatHistory, .agentChatStreaming, .agentCheckToast, .agentCheckToastProblem:
            AgentChatDemo.seedThread(store: store, projectID: projectID, requests: 2, contextTokens: 31_200)
        case .agentChatBanner:
            AgentChatDemo.seedThread(store: store, projectID: projectID, requests: 2, contextTokens: 162_400)
        case .agentAsk, .agentAskArrives, .agentAccessoryAsk:
            AgentChatDemo.seedThread(store: store, projectID: projectID, requests: 1, contextTokens: 24_600)
            AgentChatDemo.seedAsk(store: store, projectID: projectID)
        case .agentNetworkAsk:
            AgentChatDemo.seedThread(store: store, projectID: projectID, requests: 1, contextTokens: 24_600)
            AgentChatDemo.seedNetworkAsk(store: store, projectID: projectID)
        case .agentChatUnusable:
            AgentChatDemo.seedThread(store: store, projectID: projectID, requests: 0, contextTokens: 0, corrupt: true)
        case .agentChatInterrupted:
            AgentChatDemo.seedInterrupted(store: store, projectID: projectID)
        case .agentChatRetry:
            AgentChatDemo.seedFailedRequest(store: store, projectID: projectID)
        case .agentChatAnswer, .agentChatBuiltReply:
            AgentChatDemo.seedReply(store: store, projectID: projectID, answered: scene == .agentChatAnswer)
        case .agentChatReviewFindings, .agentChatReviewClean:
            AgentChatDemo.seedReview(store: store, projectID: projectID, clean: scene == .agentChatReviewClean)
        case .agentChatCostPartial:
            AgentChatDemo.seedThread(store: store, projectID: projectID, requests: 2, contextTokens: 31_200, costs: [0.06, nil])
        case .agentChatCostTiny:
            AgentChatDemo.seedThread(store: store, projectID: projectID, requests: 1, contextTokens: 6_400, costs: [0.004])
        case .agentChats, .agentChatsRename, .agentChatsDelete, .agentNewChatConfirm:
            AgentChatDemo.seedChatList(store: store, projectID: projectID)
        case .agentChatAttachments, .agentChatAttachmentsSeen, .agentChatAttachmentsPasted:
            AgentChatDemo.seedThread(store: store, projectID: projectID, requests: 1, contextTokens: 24_600)
        case .agentChatWeb:
            AgentChatDemo.seedThread(store: store, projectID: projectID, requests: 0, contextTokens: 24_600, includingWeb: true)
        case .agentChatAssets:
            AgentChatDemo.seedThread(store: store, projectID: projectID, requests: 0, contextTokens: 24_600, includingAssets: true)
            seedAssets(store: store, projectID: projectID)
        case .agentChatScreenshot:
            AgentChatDemo.seedThread(store: store, projectID: projectID, requests: 0, contextTokens: 24_600, includingScreenshots: true)
            Self.seedScreenshots()
        case .agentSteps, .agentStepsFailed, .agentRunHang:
            seedStepsThread(scene, store: store, projectID: projectID)
        default:
            break
        }
    }

    @MainActor
    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {
        try? await Task.sleep(for: Self.settle)
        switch scene {
        case .appsGrid, .appsEmpty, .editIcon, .addToHome, .exportSheet, .exportSheetProgress, .exportSheetError, .exportSheetReady, .exportSheetAltStore, .agentActivity, .agentActivityLarge, .agentCheck,
             .agentCheckDone, .agentCheckDriving, .agentCheckToast, .agentCheckToastProblem, .agentLiveWriting, .agentLiveError, .agentLiveFixed, .agentLiveEditing,
             .guestCapsule, .guestCapsuleError, .projectNotes, .projectNotesEmpty, .projectNotesLocked, .templatePicker, .checkpoints, .checkpointsLocked, .checkpointsEmpty,
             .notificationsList, .notificationsEmpty, .buildSettings, .buildSettingsSwift6, .buildSettingsSDK,
             .importMenu, .importGitHub, .importGitHubError, .importCollision, .importRefused, .importReport:
            break
        case .list, .agentPrompt, .agentRunning, .agentSuccess, .agentFailed, .agentNeedsKey,
             .agentEval, .agentEvalConfirm, .agentEvalRunning, .agentEvalSummary, .agentEvalCapped, .agentEvalExport, .agentChatEmpty, .agentChatModelPicker, .agentChatModelPicked, .agentChatRunning, .agentChatBackgroundOff, .agentChatStreaming, .agentChatSteerQueued, .agentChatSteerDelivered,
             .agentChatHistory, .agentChatBanner, .agentChatFailed, .agentChatContextFull, .agentChatUnusable, .agentChatInterrupted, .agentChatRetry, .agentChatAnswer, .agentChatBuiltReply, .agentChatReviewFindings, .agentChatReviewClean, .agentChatCostPartial, .agentChatCostTiny, .agentAsk, .agentAskArrives, .agentNetworkAsk, .agentChatAssets, .agentChatScreenshot, .agentChatWeb, .agentChatAttachments, .agentChatAttachmentsSeen, .agentChatAttachmentsPasted, .agentChatShotDraft, .assets, .assetsAttachments, .assetsExpanded, .assetsFolderMenu, .assetsMove, .assetsDeleteFolder, .networkAccess, .packagesEmpty, .packagesList, .packagesAdding, .packagesError,
             .agentAccessory, .agentAccessoryAsk, .agentChats, .agentChatsRename, .agentChatsDelete, .agentNewChatConfirm:
            break
        case .agentSteps, .agentStepsFailed, .agentRunHang:
            break
        case .editor where isSDKMissing:
            break
        case .editor, .editorAppRunning, .crashNotice, .crashLog:
            // The status line and the "App running." notice follow a build, as they do after Run.
            await model.build()
        case .error:
            breakContentView(model)
            await model.build()
            if let first = model.diagnostics.first(where: { $0.severity == .error }) { model.open(first) }
            if let warning = model.diagnostics.first(where: { $0.severity == .warning }) { model.open(warning) }
            if let first = model.diagnostics.first(where: { $0.severity == .error }) { model.open(first) }
            // Dismiss the keyboard the jump raised so the highlights are visible in the capture.
            try? await Task.sleep(for: Self.settle)
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        case .status:
            await model.build()
            let original = model.selectedText
            breakContentView(model)
            await model.build()
            model.textChanged(original, in: "ContentView.swift")
            await model.build()
            showStatus()
        }
    }

    @MainActor
    private func breakContentView(_ model: ProjectEditorModel) {
        model.select("ContentView.swift")
        let broken = model.selectedText
            .replacingOccurrences(of: "    let city = \"Lisbon\"\n",
                                  with: "    let city = \"Lisbon\"\n    let high: Int = \"24°\"\n")
            .replacingOccurrences(of: "        let symbol = ",
                                  with: "        let unusedIndex = forecast.count\n        let symbol = ")
        model.textChanged(broken, in: "ContentView.swift")
    }

    /// The card after the chat's follow-up: a refresh button that reshuffles the forecast.
    nonisolated static let weatherCardWithRefresh = weatherCard
        .replacingOccurrences(of: "    private let forecast = [21, 23, 19, 24, 22]",
                              with: "    @State private var forecast = [21, 23, 19, 24, 22]")
        .replacingOccurrences(of: "                Toggle(\"Celsius\", isOn: $isCelsius)\n",
                              with: "                Toggle(\"Celsius\", isOn: $isCelsius)\n                Button(\"Refresh\") { forecast.shuffle() }\n")

    /// The card with a type error the stub builder reports, for the follow-up that never compiles.
    nonisolated static let weatherCardBroken = weatherCard
        .replacingOccurrences(of: "    let city = \"Lisbon\"\n", with: "    let city = \"Lisbon\"\n    let high: Int = \"24°\"\n")

    nonisolated static let weatherCard = """
    import SwiftUI

    // A compact forecast card, rebuilt on device.
    struct ContentView: View {
        let city = "Lisbon"
        @State private var isCelsius = true
        private let forecast = [21, 23, 19, 24, 22]

        var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                Text(city)
                    .font(.largeTitle.bold())
                Text(isCelsius ? "21°C" : "70°F")
                    .font(.system(size: 64, weight: .thin))
                HStack(spacing: 12) {
                    ForEach(forecast.indices, id: \\.self) { day in
                        dayColumn(day)
                    }
                }
                Toggle("Celsius", isOn: $isCelsius)
            }
            .padding(24)
        }

        private func dayColumn(_ day: Int) -> some View {
            let symbol = day.isMultiple(of: 2) ? "sun.max.fill" : "cloud.sun.fill"
            return VStack(spacing: 6) {
                Image(systemName: symbol)
                Text("\\(forecast[day])°")
                    .monospacedDigit()
            }
        }
    }

    """
}
