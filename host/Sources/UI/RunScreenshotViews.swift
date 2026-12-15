import EditRunKit
import SwiftUI
import UIKit

private struct ScreenshotStoreKey: EnvironmentKey {
    static let defaultValue: (any ScreenshotStore)? = nil
}

extension EnvironmentValues {
    /// Where the feed finds the screenshots the agent took; nil where there are none to show (the thumbnail falls back to a symbol).
    var screenshotStore: (any ScreenshotStore)? {
        get { self[ScreenshotStoreKey.self] }
        set { self[ScreenshotStoreKey.self] = newValue }
    }
}

/// Loads a stored screenshot off the main actor. Nil while loading, and when the file is gone.
private struct StoredScreenshot {
    static func load(_ ref: ScreenshotRef, from store: (any ScreenshotStore)?) async -> UIImage? {
        guard let store else { return nil }
        return await Task.detached(priority: .utility) { store.read(ref).flatMap(UIImage.init(data:)) }.value
    }
}

/// What the agent saw when it ran the app: a small picture on the run's row. Tapping opens it full size.
struct RunScreenshotThumbnail: View {
    let ref: ScreenshotRef
    /// Which of a run's pictures this is (1-based) and how many it took; nil for a run's only picture.
    var position: (index: Int, of: Int)?
    @Environment(\.screenshotStore) private var store
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 44
    @Environment(\.colorScheme) private var colorScheme
    @State private var image: UIImage?
    @State private var isShowingViewer = false

    /// The separator color, which reads in light mode. In dark it is barely lighter than the card behind a black
    /// screenshot, so the hairline is a light, translucent stroke there.
    private var edge: Color { colorScheme == .dark ? Color.white.opacity(0.3) : Color(uiColor: .separator) }

    private var label: String {
        let run = ref.run.replacingOccurrences(of: "app-run-", with: "run ")
        guard let position else { return "Screenshot from \(run)" }
        return "Screenshot \(position.index) of \(position.of) from \(run)"
    }

    var body: some View {
        Button { isShowingViewer = true } label: { thumbnail }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityHint("Shows what the agent saw")
            .accessibilityAddTraits(.isImage)
            .task(id: ref.file) { image = await StoredScreenshot.load(ref, from: store) }
            .sheet(isPresented: $isShowingViewer) { ScreenshotViewer(ref: ref, title: label) }
    }

    @ViewBuilder private var thumbnail: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary).imageScale(.medium)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary)
            }
        }
        .frame(width: height * CGFloat(max(ref.width, 1)) / CGFloat(max(ref.height, 1)), height: height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(edge, lineWidth: 1))
    }
}

/// The screenshot full size, scaled to fit.
struct ScreenshotViewer: View {
    let ref: ScreenshotRef
    let title: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.screenshotStore) private var store
    @State private var image: UIImage?
    @State private var didFail = false

    var body: some View {
        NavigationStack {
            Group {
                if let image {
                    Image(uiImage: image).resizable().scaledToFit().padding()
                        .accessibilityLabel("What the agent saw")
                } else if didFail {
                    ContentUnavailableView("Screenshot unavailable", systemImage: "photo",
                                           description: Text("The file is no longer on this device."))
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(.systemBackground))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            image = await StoredScreenshot.load(ref, from: store)
            didFail = image == nil
        }
    }
}
