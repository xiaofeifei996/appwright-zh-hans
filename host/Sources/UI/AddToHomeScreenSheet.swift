import EditRunKit
import SwiftUI
import UIKit

/// Walks the user through putting an app on the Home Screen: save the icon, build a one-action shortcut in the
/// Shortcuts app, add it to the Home Screen. iOS doesn't let an app create the shortcut itself.
struct AddToHomeScreenSheet: View {
    private static let endID = "end"
    static let shortcutsURL = URL(string: "shortcuts://")!

    let app: BuiltApp
    /// Screenshot scenes only: scroll to the end so the lower steps and Copy Link are in frame.
    var scrollsToEnd = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @ScaledMetric(relativeTo: .headline) private var badgeSize: CGFloat = 30

    @State private var iconFile: URL?
    @State private var iconError: String?
    @State private var shortcutsMessage: String?
    @State private var didCopyLink = false

    private var runLink: URL { RunLink.url(projectID: app.id) }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 20) {
                        preview
                        steps
                        copyLink.id(Self.endID)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
                .task {
                    guard scrollsToEnd else { return }
                    try? await Task.sleep(for: .milliseconds(600))
                    proxy.scrollTo(Self.endID, anchor: .bottom)
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Add to Home Screen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.fontWeight(.semibold) }
            }
            .task { renderIcon() }
            .onDisappear { if let iconFile { AppIconRenderer.discard(iconFile) } }
        }
    }

    // MARK: Preview

    private var preview: some View {
        VStack(spacing: 10) {
            AppIconView(icon: app.icon, size: 112)
                .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
            Text(app.name)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("Tapping the icon opens this app straight away.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 16)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Icon preview for \(app.name)")
    }

    // MARK: Steps

    private var steps: some View {
        VStack(spacing: 12) {
            step(1, title: "Save the icon", detail: "Save Image or Save to Files, so you can pick it in step 3.") {
                saveIconButton
                if let iconError { Text(iconError).font(.footnote).foregroundStyle(.red) }
            }
            step(2, title: "Make a shortcut",
                 detail: "In Shortcuts, tap +, add the “Open App” action from Appwright and choose \(app.name).") {
                Button { openShortcuts() } label: { Label("Open Shortcuts", systemImage: "arrow.up.forward.app") }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                if let shortcutsMessage { Text(shortcutsMessage).font(.footnote).foregroundStyle(.red) }
            }
            step(3, title: "Add it to the Home Screen",
                 detail: "Tap Share, then Add to Home Screen. Tap the icon, choose the saved image, then name it \(app.name).") {
                EmptyView()
            }
        }
    }

    @ViewBuilder private var saveIconButton: some View {
        if let iconFile {
            ShareLink(item: iconFile, preview: SharePreview(iconFile.lastPathComponent, image: Image(uiImage: previewImage))) {
                Label("Save Icon", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        } else {
            Button { } label: { Label("Save Icon", systemImage: "square.and.arrow.down") }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(true)
        }
    }

    private var previewImage: UIImage {
        iconFile.flatMap { UIImage(contentsOfFile: $0.path) } ?? UIImage()
    }

    /// Number badge beside the text; at accessibility sizes the badge sits above it so the text keeps the full width.
    private func step<Actions: View>(_ number: Int, title: String, detail: String,
                                     @ViewBuilder actions: () -> Actions) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
        return layout {
            Text("\(number)")
                .font(.headline.monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: badgeSize, height: badgeSize)
                .background(Circle().fill(Color.accentColor))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                actions()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Step \(number): \(title)")
    }

    // MARK: Copy link

    private var copyLink: some View {
        VStack(spacing: 4) {
            Text("Prefer the “Open URLs” action? Use this link instead.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                UIPasteboard.general.string = runLink.absoluteString
                didCopyLink = true
            } label: {
                Label(didCopyLink ? "Copied" : "Copy Link", systemImage: didCopyLink ? "checkmark" : "link")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .sensoryFeedback(.success, trigger: didCopyLink)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Actions

    private func renderIcon() {
        guard iconFile == nil else { return }
        do {
            iconFile = try AppIconRenderer.writePNG(for: app.icon, appName: app.name)
        } catch {
            iconError = "Couldn't create the icon image."
        }
    }

    private func openShortcuts() {
        shortcutsMessage = nil
        openURL(Self.shortcutsURL) { accepted in
            if !accepted { shortcutsMessage = "Couldn't open Shortcuts. Open it from the Home Screen." }
        }
    }
}
