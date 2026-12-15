import EditRunKit
import SwiftUI

/// Where a Settings row (or a screenshot scene) goes.
enum SettingsDestination: Hashable {
    case model(query: String)
    case key(KeyScreenKind)
    /// The custom server form, optionally with a typed draft whose errors show at once.
    case customServer(preset: CustomEndpointDraft?)
    case signingRuntime
    /// The GitHub token for importing private repos; offered where the app has a real environment.
    case gitHub
    case iosSDK
    /// One SDK version's screen, pushed from the list.
    case iosSDKVersion(String)
    case acknowledgements
    case whatsNew
    case developer
    case buildStatus
}

private struct PopSettingsToRootKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

extension EnvironmentValues {
    /// Pops Settings back to its root screen.
    var popSettingsToRoot: @MainActor () -> Void {
        get { self[PopSettingsToRootKey.self] }
        set { self[PopSettingsToRootKey.self] = newValue }
    }
}

/// The Settings navigation: the root screen and every screen it pushes. `developer` is present where the app has a
/// real environment (the root tabs); the chat and eval screens open Settings for keys only.
struct SettingsStack: View {
    let settings: AgentSettingsModel
    var developer: EditorEnvironment?
    /// Screenshot scenes state the signing and runtime state; nil reads the real one.
    var signingOverride: SigningRuntimeSnapshot?

    @State private var path: [SettingsDestination]
    @Environment(RuntimeServices.self) private var runtime

    init(settings: AgentSettingsModel, developer: EditorEnvironment? = nil, initialPath: [SettingsDestination] = [],
         signingOverride: SigningRuntimeSnapshot? = nil) {
        self.settings = settings
        self.developer = developer
        self.signingOverride = signingOverride
        _path = State(initialValue: initialPath)
    }

    private var signing: SigningRuntimeSnapshot { signingOverride ?? runtime.signingSnapshot }

    var body: some View {
        NavigationStack(path: $path) {
            SettingsRootView(settings: settings, developer: developer, signing: signing)
                .navigationDestination(for: SettingsDestination.self) { destination($0) }
        }
        .environment(\.popSettingsToRoot) { path.removeAll() }
    }

    @ViewBuilder private func destination(_ destination: SettingsDestination) -> some View {
        switch destination {
        case .model(let query):
            ModelPickerView(settings: settings, mode: .chat, selected: settings.model, query: query, onPick: settings.select)
        case .key(let kind): KeyScreenDestination(kind: kind, settings: settings)
        case .customServer(let preset):
            if let providers = settings.providers { CustomServerView(providers: providers, preset: preset) }
        case .signingRuntime:
            SigningRuntimeView(snapshot: signing, onImportStore: runtime.beginImport, onImportFile: runtime.importFile)
        case .gitHub:
            if let developer { KeyScreen(spec: .gitHub, backing: GitHubTokenBacking(developer.gitHubToken)) }
        case .iosSDK: IOSSDKView()
        case .iosSDKVersion(let version): SDKVersionView(version: version)
        case .acknowledgements: AcknowledgementsView()
        case .whatsNew: WhatsNewHistoryView()
        case .developer:
            if let developer { DeveloperView(env: developer) }
        case .buildStatus:
            if let developer { BuildStatusView(store: developer.store, session: developer.session, isEmbedded: true) }
        }
    }
}

/// A provider's key screen with its backing: pushed from Settings, the welcome flow and the "Add an API key" sheet.
struct KeyScreenDestination: View {
    let kind: KeyScreenKind
    let settings: AgentSettingsModel

    var body: some View {
        let spec = KeyScreenSpec.for(kind)
        switch kind {
        case .anthropic: KeyScreen(spec: spec, backing: AnthropicKeyBacking(settings))
        case .braveSearch: KeyScreen(spec: spec, backing: BraveKeyBacking(settings))
        case .provider(let provider):
            if let providers = settings.providers { KeyScreen(spec: spec, backing: ProviderKeyBacking(providers, provider: provider)) }
        }
    }
}

/// The Settings sheet as both root tabs present it: Settings with the Developer screen available.
struct SettingsSheet: View {
    let env: EditorEnvironment
    /// Opens straight to a screen (the pipeline notice sends people to Signing & Runtime).
    var initialPath: [SettingsDestination]?

    var body: some View {
        SettingsStack(settings: env.agentSettings, developer: env, initialPath: initialPath ?? env.scenario?.settingsPath ?? [],
                      signingOverride: env.scenario?.signingDemo)
    }
}

/// The gear in each root tab's toolbar.
struct SettingsToolbarButton: View {
    let action: () -> Void

    var body: some View {
        Button("Settings", systemImage: "gearshape", action: action)
    }
}
