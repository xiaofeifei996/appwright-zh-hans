#if DEBUG
import EditRunKit
import Foundation

/// Screenshot scenes for the first-run flow and the "Add an API key" sheet (`-welcome-demo <scene>`). Each opens
/// with its screens already pushed, as taps would have. Keys and lists are in memory; nothing touches the network,
/// the Keychain or the app's own "seen the welcome" flag. Pass `-sdk-missing` for the in-memory iOS SDK model and
/// `-welcome-demo-scroll-bottom` to open each screen at its end.
@MainActor
struct WelcomeDemoScenario: ScriptedScenario {
    static let flag = "-welcome-demo"
    static let scrollBottomFlag = "-welcome-demo-scroll-bottom"

    enum Scene: String, CaseIterable {
        case welcome
        case sdk
        case agent
        /// Step 3 after a key was saved: the row shows its status and the button reads Done.
        case agentKeySaved = "agent-key-saved"
        /// A provider's key screen pushed inside the flow.
        case agentKeyScreen = "agent-key-screen"
        /// "New with Agent" with no key.
        case addKey = "add-key"
        /// A key saved for OpenAI while the chosen model is still Anthropic's: the sheet asks for a model.
        case addKeyModel = "add-key-model"
    }

    let scene: Scene
    let settings: AgentSettingsModel
    let openProjectID: UUID? = nil

    var welcomePath: [WelcomeDestination]? {
        switch scene {
        case .welcome: []
        case .sdk: [.sdk]
        case .agent, .agentKeySaved: [.sdk, .agent]
        case .agentKeyScreen: [.sdk, .agent, .key(.provider(.openai))]
        case .addKey, .addKeyModel: nil
        }
    }

    var opensAddAPIKey: Bool { welcomePath == nil }

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    static func startsScrolledToBottom(_ args: [String]) -> Bool {
        args.contains(flag) && args.contains(scrollBottomFlag)
    }

    /// A private defaults domain, wiped each launch, for the flow's flag.
    static func flagStorage() -> UserDefaults {
        let suite = "studio.blackpaw.appwright.welcome-demo"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    static func fromLaunchArguments(_ args: [String]) -> WelcomeDemoScenario? {
        guard let index = args.firstIndex(of: flag), index + 1 < args.count, let scene = Scene(rawValue: args[index + 1]) else {
            return nil
        }
        return WelcomeDemoScenario(scene: scene)
    }

    private init(scene: Scene) {
        self.scene = scene
        let keys: [ModelProvider: String] = scene == .addKeyModel ? [.openai: "sk-proj-demo1234"] : [:]
        let lists = DemoModelLists(now: Date(), cache: scene == .addKeyModel ? SettingsDemoData.cache : [:])
        let providers = ProvidersSettingsModel(keyStore: { MemoryKeyStore(key: keys[$0]) }, lists: lists,
                                               customStore: DemoCustomStore(nil))
        settings = AgentSettings.demo(key: scene == .agentKeySaved ? "sk-ant-api03-demo1234" : nil, providerKeys: keys,
                                      models: SettingsDemoData.models, providers: providers)
    }
}
#endif
