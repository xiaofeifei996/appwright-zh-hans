import EditRunKit
import SwiftUI

/// Settings: a short hub in the style of the iOS Settings app. Every detail is one push away.
struct SettingsRootView: View {
    let settings: AgentSettingsModel
    /// Present where the app has a real environment (the root tabs): the Developer row and its gate.
    var developer: EditorEnvironment?
    let signing: SigningRuntimeSnapshot

    /// Bumped by the unlocking tap: drives the haptic and the toast.
    @State private var unlocks = 0
    @State private var isShowingUnlockToast = false

    private static let toastDuration: Duration = .seconds(2)

    var body: some View {
        Form {
            modelSection
            providersSection
            toolsSection
            importSection
            deviceSection
            aboutSection
        }
        .settingsAccessibilityLayout()
        .listSectionSpacing(.compact)
        .overlay(alignment: .bottom) {
            if isShowingUnlockToast {
                DeveloperUnlockedToast()
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.35), value: isShowingUnlockToast)
        .animation(.default, value: developer?.developerTools.isVisible)
        .sensoryFeedback(.success, trigger: unlocks)
        .task(id: unlocks) {
            guard unlocks > 0 else { return }
            isShowingUnlockToast = true
            try? await Task.sleep(for: Self.toastDuration)
            isShowingUnlockToast = false
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { SheetCloseButton() }
        }
    }

    // MARK: Sections

    private var modelSection: some View {
        Section {
            NavigationLink(value: SettingsDestination.model(query: "")) {
                SettingsRow(icon: .model, title: "Model", value: AgentModelBadge.name(settings.model))
            }
        } footer: {
            Text("New chats start with this model.")
        }
    }

    private var providersSection: some View {
        Section {
            NavigationLink(value: SettingsDestination.key(.anthropic)) {
                SettingsRow(icon: .anthropic, title: "Anthropic",
                            status: .anthropic(hasKey: settings.hasKey, testState: settings.testState))
            }
            if let providers = settings.providers {
                ForEach(ProvidersSettingsModel.keyedProviders, id: \.self) { provider in
                    NavigationLink(value: SettingsDestination.key(.provider(provider))) {
                        SettingsRow(icon: .provider(provider), title: provider.displayName,
                                    status: .provider(providers.status(provider)))
                    }
                }
                NavigationLink(value: SettingsDestination.customServer(preset: nil)) {
                    SettingsRow(icon: .custom, title: providers.custom?.name ?? "Add Custom Server",
                                status: .customServer(config: providers.custom, status: providers.customStatus))
                }
            }
        } header: {
            Text("Providers")
        } footer: {
            Text("Keys stay in this device's Keychain and go only to their provider.")
        }
    }

    private var toolsSection: some View {
        Section {
            NavigationLink(value: SettingsDestination.key(.braveSearch)) {
                SettingsRow(icon: .webSearch, title: "Web Search", status: .webSearch(hasKey: settings.hasSearchKey))
            }
        }
    }

    /// Only where the app has a real environment: the token is the environment's, and import lives on the project list.
    @ViewBuilder private var importSection: some View {
        if let developer {
            Section {
                NavigationLink(value: SettingsDestination.gitHub) {
                    SettingsRow(icon: .gitHub, title: "GitHub",
                                status: RowStatus(text: developer.gitHubToken.hasToken ? "Token Saved" : "Not Set"))
                }
            } header: {
                Text("Import")
            } footer: {
                Text("A token is needed only to import private repos.")
            }
        }
    }

    private var deviceSection: some View {
        Section {
            NavigationLink(value: SettingsDestination.signingRuntime) {
                SettingsRow(icon: .signing, title: "Signing & Runtime", status: signing.status)
            }
        }
    }

    /// Version, Acknowledgements and, once unlocked, Developer. Tapping the version seven times unlocks Developer.
    private var aboutSection: some View {
        Section {
            Button(action: tapVersion) {
                SettingsRow(icon: .version, title: "Version", value: Self.version)
            }
            .tint(.primary)
            NavigationLink(value: SettingsDestination.whatsNew) {
                SettingsRow(icon: .whatsNew, title: "What's New")
            }
            NavigationLink(value: SettingsDestination.acknowledgements) {
                SettingsRow(icon: .acknowledgements, title: "Acknowledgements")
            }
            if let developer, developer.developerTools.isVisible {
                NavigationLink(value: SettingsDestination.developer) {
                    SettingsRow(icon: .developer, title: "Developer")
                }
            }
        }
    }

    /// "0.11 (11)" from the bundle; "0.0 (1)" in development builds.
    private static var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let short = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    private func tapVersion() {
        guard let gate = developer?.developerTools, gate.registerVersionTap() else { return }
        unlocks += 1
        AccessibilityNotification.Announcement("Developer tools are on").post()
    }
}
