import EditRunKit
import SwiftUI

/// Why the agent needs the user's own key, and the providers in Settings order, each opening its existing key screen.
/// The welcome flow's last step and, on its own, the "Add an API key" sheet.
struct AgentKeySetupView: View {
    let settings: AgentSettingsModel
    let title: String
    /// The provider an open chat is pinned to, which needs its own key; nil follows Settings.
    var chatProvider: ModelProvider?

    var body: some View {
        let state = AgentKeySetupState(settings: settings, chatProvider: chatProvider)
        Form {
            Section {
                WelcomeStepHeader(symbol: "sparkles", tint: .purple, title: title, message: state.message)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 8, trailing: 4))
            Section {
                ForEach(AgentProviderChoice.all) { choice in
                    NavigationLink(value: Self.destination(choice.provider)) {
                        AgentProviderRow(choice: choice, status: status(choice.provider))
                    }
                }
            } header: {
                Text("Providers")
            } footer: {
                if !state.showsModelChoice { Text(AgentKeySetupCopy.footer) }
            }
            if state.showsModelChoice {
                Section {
                    NavigationLink(value: WelcomeDestination.model) {
                        SettingsRow(icon: .model, title: "Model", value: AgentModelBadge.name(settings.model))
                    }
                } footer: {
                    Text(AgentKeySetupCopy.modelFooter)
                }
            }
        }
        .settingsAccessibilityLayout()
        .listSectionSpacing(.compact)
        .welcomeDemoScrollAnchor()
        // The header carries the title in large type, so the bar has none.
        .navigationBarTitleDisplayMode(.inline)
    }

    static func destination(_ provider: ModelProvider) -> WelcomeDestination {
        switch provider {
        case .anthropic: .key(.anthropic)
        case .custom: .customServer
        default: .key(.provider(provider))
        }
    }

    /// A row's status once it has a key; nothing before, so a fresh list reads as a plain choice.
    private func status(_ provider: ModelProvider) -> RowStatus? {
        switch provider {
        case .anthropic:
            settings.hasKey ? .anthropic(hasKey: true, testState: settings.testState) : nil
        case .custom:
            settings.providers.flatMap { .customServer(config: $0.custom, status: $0.customStatus) }
        default:
            settings.providers.flatMap { $0.status(provider) == .noKey ? nil : .provider($0.status(provider)) }
        }
    }
}

/// A provider: its Settings icon, name and one line saying what it is, and its status once a key is saved.
private struct AgentProviderRow: View {
    let choice: AgentProviderChoice
    let status: RowStatus?

    var body: some View {
        LabeledContent {
            if let status { RowStatusView(status: status) }
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.title)
                    Text(choice.detail).font(.subheadline).foregroundStyle(.secondary)
                }
            } icon: {
                SettingsIconTile(icon: .provider(choice.provider))
            }
        }
    }
}

/// A step's heading inside its list: a symbol, the title in large type and a short explanation.
/// Centred at regular sizes; leading at accessibility sizes, where a centred paragraph is hard to follow.
struct WelcomeStepHeader: View {
    let symbol: String
    let tint: Color
    let title: String
    let message: String

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        VStack(alignment: isLarge ? .leading : .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(.largeTitle).weight(.medium))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(LocalizedStringKey(title))
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(isLarge ? .leading : .center)
        .frame(maxWidth: .infinity, alignment: isLarge ? .leading : .center)
        .padding(.top, 8)
    }
}

/// The screens the agent step pushes: a key screen, the custom server form, or the model list. A key screen offers
/// Done once any key is saved, which closes the sheet.
struct AgentKeyDestinationView: View {
    let destination: WelcomeDestination
    let settings: AgentSettingsModel
    var chatProvider: ModelProvider?
    let onDone: () -> Void

    var body: some View {
        switch destination {
        case .key(let kind):
            KeyScreenDestination(kind: kind, settings: settings)
                .toolbar {
                    if AgentKeySetupState(settings: settings, chatProvider: chatProvider).action == .done {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(WelcomeFlow.AgentStepAction.done.title, action: onDone).fontWeight(.semibold)
                        }
                    }
                }
        case .customServer:
            if let providers = settings.providers { CustomServerView(providers: providers) }
        case .model:
            ModelPickerView(settings: settings, mode: .chat, selected: settings.model, onPick: settings.select)
        case .sdk, .agent:
            EmptyView()
        }
    }
}

/// The agent step on its own, for an agent action made without a usable key ("New with Agent", a chat message).
struct AddAPIKeySheet: View {
    let settings: AgentSettingsModel
    /// The provider the chat is pinned to; nil for "New with Agent", which follows Settings.
    var chatProvider: ModelProvider?
    @State private var path: [WelcomeDestination] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            AgentKeySetupView(settings: settings, title: AgentKeySetupCopy.addKeyTitle, chatProvider: chatProvider)
                .toolbar { AgentStepToolbar(settings: settings, chatProvider: chatProvider) { dismiss() } }
                .navigationDestination(for: WelcomeDestination.self) { destination in
                    AgentKeyDestinationView(destination: destination, settings: settings, chatProvider: chatProvider) { dismiss() }
                }
        }
    }
}

extension View {
    /// Screenshot scenes (DEBUG, `-welcome-demo-scroll-bottom`) open the step scrolled to its end.
    @ViewBuilder func welcomeDemoScrollAnchor() -> some View {
        #if DEBUG
        if WelcomeDemoScenario.startsScrolledToBottom(CommandLine.arguments) {
            background(DemoScrollToEnd().frame(width: 0, height: 0))
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if DEBUG
/// Scrolls the frontmost sheet's main scroll view to its end once it has laid out. A Form ignores
/// `defaultScrollAnchor`, and the iOS SDK screen is reused unchanged, so this works from outside the content.
private struct DemoScrollToEnd: UIViewRepresentable {
    private static let settle: TimeInterval = 1

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle) { [weak view] in
            guard let window = view?.window else { return }
            // A lazy list grows as it scrolls: repeat until the end stops moving.
            for _ in 0..<4 { Self.scrollToEnd(in: window) }
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    private static func scrollToEnd(in window: UIWindow) {
        var top = window.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        guard let root = top?.view, let scroll = largestScrollView(in: root) else { return }
        scroll.layoutIfNeeded()
        let end = scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: max(end, -scroll.adjustedContentInset.top)), animated: false)
        scroll.layoutIfNeeded()
    }

    private static func largestScrollView(in view: UIView) -> UIScrollView? {
        var found: [UIScrollView] = []
        func walk(_ v: UIView) {
            if let s = v as? UIScrollView, !s.isHidden, s.window != nil, s.bounds.height > 100 { found.append(s) }
            v.subviews.forEach(walk)
        }
        walk(view)
        return found.max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }
}
#endif
