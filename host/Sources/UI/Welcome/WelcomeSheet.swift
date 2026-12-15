import EditRunKit
import SwiftUI

/// The first-run flow, shown once: Welcome, the iOS SDK, then the optional AI agent. Back is the navigation bar's;
/// steps 2 and 3 can be skipped. Leaving it by any route is remembered by `WelcomeFlow`.
struct WelcomeSheet: View {
    @Bindable var flow: WelcomeFlow
    let settings: AgentSettingsModel
    @Environment(SDKLibrary.self) private var sdk

    var body: some View {
        NavigationStack(path: $flow.path) {
            WelcomeIntroView(onContinue: flow.continueFromWelcome)
                .navigationDestination(for: WelcomeDestination.self, destination: destination)
        }
        // Each step says how to move on; a stray swipe shouldn't end the flow before the user has read it.
        .interactiveDismissDisabled()
    }

    @ViewBuilder private func destination(_ destination: WelcomeDestination) -> some View {
        switch destination {
        case .sdk:
            SDKVersionView(version: sdk.defaultVersion, ownsPrompts: true)
                .welcomeDemoScrollAnchor()
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        let action = WelcomeFlow.SDKStepAction(sdk.defaultEntry?.model.phase ?? .missing)
                        Button(action.title, action: flow.leaveSDKStep)
                            .fontWeight(action == .continue ? .semibold : .regular)
                    }
                }
        case .agent:
            AgentKeySetupView(settings: settings, title: AgentKeySetupCopy.title)
                .toolbar { AgentStepToolbar(settings: settings, action: flow.finish) }
        case .key, .customServer, .model:
            AgentKeyDestinationView(destination: destination, settings: settings, onDone: flow.finish)
        }
    }
}

/// "Not now" until a key is saved, then "Done": both close the sheet.
struct AgentStepToolbar: ToolbarContent {
    let settings: AgentSettingsModel
    var chatProvider: ModelProvider?
    let action: () -> Void

    var body: some ToolbarContent {
        switch AgentKeySetupState(settings: settings, chatProvider: chatProvider).action {
        case .notNow:
            ToolbarItem(placement: .topBarTrailing) { Button(WelcomeFlow.AgentStepAction.notNow.title, action: action) }
        case .done:
            ToolbarItem(placement: .confirmationAction) {
                Button(WelcomeFlow.AgentStepAction.done.title, action: action).fontWeight(.semibold)
            }
        }
    }
}

/// Step 1: what Appwright is, in three lines, and Continue.
struct WelcomeIntroView: View {
    let onContinue: () -> Void

    @ScaledMetric(relativeTo: .largeTitle) private var iconSide = 88
    private static let maxIconSide: CGFloat = 128

    var body: some View {
        ScrollView {
            VStack(spacing: 36) {
                VStack(spacing: 20) {
                    AppwrightIcon(side: min(iconSide, Self.maxIconSide))
                    Text("Build iPhone apps on your iPhone")
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                }
                VStack(alignment: .leading, spacing: 28) {
                    WelcomeFeatureRow(symbol: "swift", tint: .orange, text: "Write SwiftUI apps and run them right here.")
                    WelcomeFeatureRow(symbol: "sparkles", tint: .purple,
                                      text: "Optionally, an AI agent edits and fixes them for you.")
                    WelcomeFeatureRow(symbol: "hand.raised.fill", tint: .blue, text: "No account, no tracking.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 32)
            .padding(.top, 40)
            .padding(.bottom, 24)
            .frame(maxWidth: 540)
            .frame(maxWidth: .infinity)
        }
        .welcomeDemoScrollAnchor()
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button(action: onContinue) {
                Text("Continue").font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .padding(.horizontal, 32)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .frame(maxWidth: 540)
            .frame(maxWidth: .infinity)
            .background(.bar)
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// One line of the welcome list: a tinted symbol in a fixed column and the text beside it.
private struct WelcomeFeatureRow: View {
    let symbol: String
    let tint: Color
    let text: String

    @ScaledMetric(relativeTo: .title) private var column = 40
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // At accessibility sizes the symbol goes above the text, so the text keeps the full width.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 18))
        layout {
            Image(systemName: symbol)
                .font(.title.weight(.medium))
                .foregroundStyle(tint)
                .frame(width: typeSize.isAccessibilitySize ? nil : column)
                .accessibilityHidden(true)
            Text(text)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Appwright's own icon, read from the bundle; a Swift tile if the icon can't be found.
struct AppwrightIcon: View {
    let side: CGFloat

    var body: some View {
        Group {
            if let image = Self.image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                Image(systemName: "swift")
                    .font(.system(size: side * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: side, height: side)
                    .background(Color.orange.gradient)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.225, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: side * 0.225, style: .continuous).strokeBorder(.quaternary, lineWidth: 0.5)
        }
        .accessibilityHidden(true)
    }

    /// The primary icon's largest file name from Info.plist (`AppIcon60x60`); the asset catalog serves it by name.
    private static let image: UIImage? = {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let files = primary?["CFBundleIconFiles"] as? [String]
        return files?.last.flatMap { UIImage(named: $0) } ?? UIImage(named: "AppIcon")
    }()
}
