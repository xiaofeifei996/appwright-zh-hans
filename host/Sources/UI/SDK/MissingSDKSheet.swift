import EditRunKit
import SwiftUI

/// A project's SDK version, as the item a sheet presents.
struct MissingSDKRequest: Identifiable, Equatable {
    let version: String
    var id: String { version }
}

/// Shown when Run finds the project's iOS SDK isn't installed: download it, or move the project to the default SDK.
/// Only the actions that can work are offered (`MissingSDKPrompt`). It shows the download as it runs and closes itself
/// once the SDK is installed, then Run goes on.
struct MissingSDKSheet: View {
    let version: String
    /// Writes the version into the project and runs again: "Use <version> for this project", or after its download.
    let onUseDefault: (String) -> Void
    /// The project's own SDK is installed: Run again.
    let onInstalled: () -> Void

    @Environment(SDKLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    /// The default being downloaded for "Download … and use it for this project"; written into the project once it lands.
    @State private var useAfterInstall: String?
    /// The content's height, so the sheet opens just tall enough (it scrolls, and can go large, at big text sizes).
    @State private var contentHeight: CGFloat = 300

    /// Room for the grabber and the navigation bar above the content.
    private static let chromeHeight: CGFloat = 72

    private var catalog: SDKCatalog.Catalog { SDKCatalog.Catalog(pins: library.entries.map(\.pin)) }
    /// The version whose download this sheet shows: the default being fetched for the project, else the project's own.
    private var shownVersion: String { useAfterInstall ?? version }
    private var model: SDKSetupModel? { library.entry(shownVersion)?.model }

    private var prompt: MissingSDKPrompt? {
        MissingSDKPrompt.resolve(projectVersion: version, installed: library.installedVersions, catalog: catalog,
                                 defaultVersion: library.defaultVersion)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label {
                        Text(prompt?.title ?? "This project uses the iOS \(version) SDK").font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "shippingbox").foregroundStyle(.orange)
                    }
                    if let message = prompt?.message {
                        Text(message).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    progress
                    actions
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .navigationTitle("iOS SDK")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Not now") { dismiss() } } }
            .sdkPrompts()
            .onAppear { library.isPresentingSetup = false }
            .onChange(of: library.installedVersions) { _, installed in
                if let d = useAfterInstall, installed.contains(d) {
                    dismiss()
                    onUseDefault(d)
                } else if useAfterInstall == nil, installed.contains(version) {
                    dismiss()
                    onInstalled()
                }
            }
        }
        .presentationDetents([.height(contentHeight + Self.chromeHeight), .large])
    }

    @ViewBuilder private var progress: some View {
        switch model?.phase {
        case let .downloading(completed, total, isPaused):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: Double(completed), total: Double(max(total, 1)))
                Text(isPaused ? "Paused" : "Downloading the iOS \(shownVersion) SDK…").font(.footnote).foregroundStyle(.secondary)
            }
        case .importing:
            Label("Installing the iOS \(shownVersion) SDK…", systemImage: "arrow.down.circle").font(.footnote).foregroundStyle(.secondary)
        case let .failed(problem):
            VStack(alignment: .leading, spacing: 4) {
                Text(problem.title).font(.subheadline.weight(.semibold))
                Text(problem.message).font(.footnote).foregroundStyle(.secondary)
            }
        default:
            EmptyView()
        }
    }

    private var isBusy: Bool {
        switch model?.phase {
        case .downloading, .importing: true
        default: false
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            ForEach(prompt?.actions ?? [], id: \.self) { action in
                switch action {
                case let .download(v):
                    actionButton("Download the iOS \(v) SDK", prominent: true) { useAfterInstall = nil; library.download(v) }
                case let .downloadAndUse(d):
                    actionButton("Download the iOS \(d) SDK and use it for this project", prominent: true) {
                        useAfterInstall = d
                        library.download(d)
                    }
                case let .useDefault(d):
                    actionButton("Use \(d) for this project", prominent: false) { dismiss(); onUseDefault(d) }
                }
            }
        }
        .controlSize(.large)
    }

    private func actionButton(_ title: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        let label = Text(LocalizedStringKey(title)).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity)
        return Group {
            if prominent { Button(action: action) { label }.buttonStyle(.borderedProminent) }
            else { Button(action: action) { label }.buttonStyle(.bordered) }
        }
        .disabled(isBusy)
    }
}
