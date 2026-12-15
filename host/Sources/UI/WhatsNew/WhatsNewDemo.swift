#if DEBUG
import EditRunKit
import Foundation

/// Screenshot scenes for What's New (`-whats-new-demo <single|multi|history>`): the launch sheet with one entry or
/// three fake ones, and the Settings history. The sheet always opens; the saved "last seen" build is never touched.
@MainActor
struct WhatsNewDemoScenario: ScriptedScenario {
    static let flag = "-whats-new-demo"

    enum Scene: String, CaseIterable { case single, multi, history }

    let scene: Scene
    let settings: AgentSettingsModel
    let openProjectID: UUID? = nil

    var opensAgentSettings: Bool { scene == .history }
    var settingsPath: [SettingsDestination] { scene == .history ? [.whatsNew] : [] }

    /// The entries the scene shows, and whether the launch sheet opens.
    var whatsNewDemo: (entries: [WhatsNew.Entry], opensSheet: Bool)? {
        switch scene {
        case .single: (Array(Self.fakeEntries.prefix(1)), true)
        case .multi: (Self.fakeEntries, true)
        case .history: (Self.fakeEntries, false)
        }
    }

    func drive(_ model: ProjectEditorModel, showStatus: @escaping () -> Void) async {}

    private static let fakeEntries: [WhatsNew.Entry] = [
        .init(build: 55, title: "Version 1.0 (55)", features: [
            .init(symbol: "square.stack.3d.up", title: "Several iOS SDKs",
                  detail: "Install more than one iOS SDK and choose which one new projects use."),
            .init(symbol: "slider.horizontal.3", title: "An SDK per project",
                  detail: "Each project keeps its SDK. Change it in the project's Build Settings."),
            .init(symbol: "sparkles", title: "iOS 27.3",
                  detail: "The iOS 27.3 SDK is ready to download."),
        ]),
        .init(build: 54, title: "Version 1.0 (54)", features: [
            .init(symbol: "square.and.arrow.down", title: "Import a project",
                  detail: "Bring in a zip or a GitHub repository, assets and packages included."),
            .init(symbol: "bell.badge", title: "Agent notifications",
                  detail: "Get a notification when the agent finishes or needs an answer."),
        ]),
        .init(build: 53, title: "Version 1.0 (53)", features: [
            .init(symbol: "photo.on.rectangle", title: "Asset folders",
                  detail: "Add images, colors and string catalogs; Appwright compiles them on your device."),
            .init(symbol: "shippingbox", title: "Swift packages",
                  detail: "Add a package to a project and import its modules in your code."),
        ]),
    ]

    static func fromLaunchArguments(_ args: [String]) -> WhatsNewDemoScenario? {
        guard let index = args.firstIndex(of: flag), index + 1 < args.count, let scene = Scene(rawValue: args[index + 1]) else {
            return nil
        }
        return WhatsNewDemoScenario(scene: scene)
    }

    private init(scene: Scene) {
        self.scene = scene
        let lists = DemoModelLists(now: Date(), cache: [:])
        let providers = ProvidersSettingsModel(keyStore: { _ in MemoryKeyStore(key: nil) }, lists: lists, customStore: DemoCustomStore(nil))
        settings = AgentSettings.demo(key: nil, providerKeys: [:], models: SettingsDemoData.models, providers: providers)
    }
}
#endif
