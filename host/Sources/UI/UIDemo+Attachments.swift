import EditRunKit
import SwiftUI
import UIKit

/// Screenshot scenes for attachments (`-ui-demo agent-chat-attachments`, `-seen`, `assets-attachments`).
private final class DemoNotice: AttachmentNoticeStoring {
    var hasSeenNotice: Bool
    init(seen: Bool) { hasSeenNotice = seen }
}

extension AttachmentComposer {
    /// The chat composer's starting state: empty, or the demo scene's chips when launched with one.
    @MainActor
    static func initial(arguments: [String] = DebugLaunch.arguments) -> AttachmentComposer {
        if arguments.contains("agent-chat-attachments-pasted") { return pastedDemo() }
        if arguments.contains("agent-chat-shot-draft") { return screenshotDraft() }
        let seen = arguments.contains("agent-chat-attachments-seen")
        guard seen || arguments.contains("agent-chat-attachments") else { return AttachmentComposer() }
        let composer = AttachmentComposer(notice: DemoNotice(seen: seen))
        let staging = composer.stagingDirectory
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("attachment-demo-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let results: [AttachmentStager.Staged] = UIDemoFiles.samples(in: source).map { name, url in
            (name, ProjectAttachmentStore.stage(from: url, originalName: name, into: staging))
        } + [("archive.zip", .failure(.unsupportedType("zip")))]
        composer.add(staged: results)
        return composer
    }
}

private struct DemoPasteboard: PasteboardImageReading {
    let hasImages = true
    func imageFileURLs() -> [URL] { [] }
    func otherImageData() -> Data? { nil }
    func rawImage() -> RawPastedImage? {
        UIGraphicsImageRenderer(size: CGSize(width: 480, height: 300)).image { context in
            let colors = [UIColor.systemTeal.cgColor, UIColor.systemIndigo.cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 480, y: 300), options: [])
        }.pngData().map { RawPastedImage(data: $0, fileExtension: "png") }
    }
}

extension AttachmentComposer {
    /// One image pasted from the pasteboard, as ⌘V or Paste Image would stage it (`agent-chat-attachments-pasted`).
    @MainActor
    static func pastedDemo() -> AttachmentComposer {
        let composer = AttachmentComposer(notice: DemoNotice(seen: false))
        composer.add(staged: PastedImages.stage(from: DemoPasteboard(), into: composer.stagingDirectory))
        return composer
    }
}

extension AttachmentComposer {
    /// The composer as the run bar's screenshot leaves it: one `Screenshot.png` chip (the Weather Card guest's screen).
    @MainActor
    fileprivate static func screenshotDraft() -> AttachmentComposer {
        let composer = AttachmentComposer(notice: DemoNotice(seen: false))
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("attachment-demo-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let renderer = ImageRenderer(content: DemoWeatherCard().frame(width: 393, height: 852))
        let file = source.appendingPathComponent(IncomingAttachments.screenshotName)
        try? renderer.uiImage?.pngData()?.write(to: file)
        composer.add(staged: [(file.lastPathComponent,
                               ProjectAttachmentStore.stage(from: file, originalName: file.lastPathComponent, into: composer.stagingDirectory))])
        return composer
    }
}

enum UIDemoFiles {
    /// A picture and a small CSV written to `directory`.
    static func samples(in directory: URL) -> [(String, URL)] {
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 200)).image { context in
            let colors = [UIColor.systemOrange.cgColor, UIColor.systemPink.cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 320, y: 200), options: [])
        }
        let image = directory.appendingPathComponent("Sketch.png")
        let table = directory.appendingPathComponent("scores.csv")
        try? picture.pngData()?.write(to: image)
        try? Data("name,score\nAda,12\nGrace,15\nAlan,9\n".utf8).write(to: table)
        return [("Sketch.png", image), ("scores.csv", table)]
    }
}

extension UIDemo {
    /// Two files in the project's `Attachments/`, as if attached in chat.
    @MainActor
    static func seedAttachments(store: ProjectStore, projectID: UUID) {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("attachment-demo-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let staging = source.appendingPathComponent("staged")
        let staged = UIDemoFiles.samples(in: source).compactMap { name, url in
            try? ProjectAttachmentStore.stage(from: url, originalName: name, into: staging).get()
        }
        _ = try? store.attachmentStore(for: projectID).commit(staged)
        try? FileManager.default.removeItem(at: source)
    }
}
